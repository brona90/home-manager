# Ollama, declared.
#
# Until this module existed, Ollama was the largest undeclared dependency in the
# estate: /usr/local/bin/ollama, owned by NO dpkg package (verified with
# `dpkg -S`), installed by the vendor's curl|sh script, started by a hand-rolled
# /etc/systemd/system/ollama.service, serving four models pulled by hand. Qdrant
# and SearXNG are declared and come back after a `wsl --unregister`; Ollama did
# not. The knowledge graph would return with its entities intact and recall
# nothing, because nothing could produce a query vector.
#
# See package.nix for why this is the vendor bundle rather than pkgs.ollama.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.my.ollama;

  # Pin + warm up only where there is a GPU to find. A host with no driver
  # library path gets Ollama's own autodetection (which ends in the CPU
  # runners) and none of the machinery below.
  gpu = cfg.driverLibraryPath != "" && cfg.gpuLibrary != null;

  # How long the warm-up may take before it is abandoned. The boot-time probes
  # that failed in the journal were cut off by Ollama's own ~30s watchdog, so
  # their true length is unknown; 120s is a ceiling, not an estimate. Measured
  # here: ~3.7s warm, 11s on the first run of a freshly built (never read)
  # bundle.
  warmupTimeout = 120;

  # Initialise CUDA once, through the bundle's own llama-server and the very
  # library Ollama is pinned to, BEFORE `ollama serve` starts probing -- see
  # the ExecStartPre below for why. Never fails the unit: a warm-up that finds
  # nothing still lets the server start (and fall back to the CPU, which the
  # ollama-models check below then reports).
  gpuWarmup = pkgs.writeShellApplication {
    name = "ollama-gpu-warmup";
    runtimeInputs = [pkgs.coreutils pkgs.gnugrep];
    text = ''
      lib_dir=${cfg.package}/lib/ollama
      gpu_dir="$lib_dir/${toString cfg.gpuLibrary}"
      start=$(date +%s)
      rc=0
      # The same environment Ollama gives its discovery subprocess (read from
      # its OLLAMA_DEBUG log): base libs, the one GPU library, the host driver.
      out="$(env LD_LIBRARY_PATH="$lib_dir:$gpu_dir:${cfg.driverLibraryPath}" \
        GGML_BACKEND_PATH="$gpu_dir/libggml-cuda.so" \
        timeout ${toString warmupTimeout} "$lib_dir/llama-server" --list-devices 2>&1)" || rc=$?
      secs=$(($(date +%s) - start))
      if [ "$rc" -eq 0 ] && grep -q 'CUDA0' <<<"$out"; then
        echo "ollama-gpu-warmup: ${toString cfg.gpuLibrary} initialised the GPU in ''${secs}s"
      else
        echo "ollama-gpu-warmup: no CUDA device from ${toString cfg.gpuLibrary} after ''${secs}s (exit $rc); Ollama will probe anyway and may fall back to the CPU. Last lines:" >&2
        printf '%s\n' "$out" | tail -n 5 >&2
      fi
      exit 0
    '';
  };

  pullModels = pkgs.writeShellApplication {
    name = "ollama-pull-models";
    runtimeInputs = [cfg.package pkgs.curl pkgs.coreutils pkgs.jq];
    text = ''
      url="http://${cfg.host}:${toString cfg.port}"
      # `ollama serve` binds a moment after its unit reaches "exec", so poll
      # rather than assume -- but bound the wait, so a server that never comes
      # up fails this unit loudly instead of hanging every boot forever.
      ready=0
      for _ in $(seq 1 ${toString cfg.startupWait}); do
        if curl -sf --max-time 2 "$url/api/version" >/dev/null 2>&1; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ "$ready" -ne 1 ]; then
        echo "ollama-pull-models: $url did not answer within ${toString cfg.startupWait}s; not pulling." >&2
        exit 1
      fi

      # An array, not a bare word list: with a single-element my.ollama.models
      # (the default) `for model in nomic-embed-text` is SC2043, and
      # writeShellApplication runs shellcheck at BUILD time, so that is a build
      # failure rather than a lint nit. The array is also the correct quoting
      # for a model name containing a slash, e.g. MFDoom/deepseek-coder-v2.
      models=(${lib.escapeShellArgs cfg.models})
      rc=0
      for model in "''${models[@]}"; do
        # `ollama pull` is idempotent -- an already-current model costs a
        # manifest check, not a re-download -- so this is safe on every boot.
        echo "ollama-pull-models: ensuring $model"
        ollama pull "$model" || rc=$?
      done

      # Load the resident models NOW and pin them (keep_alive -1 = never
      # unload), so the boot pays the cold start instead of the first prompt.
      # See my.ollama.residentModels for the measurements. The request is an
      # /api/embed because these are embedding models: Ollama refuses
      # /api/generate for them. A real input, not "", so the runner is
      # genuinely exercised once rather than merely spawned.
      resident=(${lib.escapeShellArgs cfg.residentModels})
      for model in "''${resident[@]}"; do
        echo "ollama-pull-models: loading $model and pinning it resident"
        body="$(jq -nc --arg m "$model" '{model: $m, input: "warm-up", keep_alive: -1}')"
        if ! curl -sf --connect-timeout 5 --max-time ${toString cfg.residentLoadTimeout} \
          -H 'content-type: application/json' -d "$body" "$url/api/embed" >/dev/null; then
          echo "ollama-pull-models: could not load $model; the first recall will pay its cold start." >&2
          rc=1
          continue
        fi
        # ...then pay the runner's first-use costs per input SHAPE here too;
        # see my.ollama.warmupInputWords. The input is N copies of one word,
        # built by jq so no length ever reaches a command line. An array for
        # the same SC2043 reason as `models` above: a one-length list written
        # as a bare word list fails the build.
        warm_words=(${toString cfg.warmupInputWords})
        for words in "''${warm_words[@]}"; do
          body="$(jq -nc --arg m "$model" --argjson n "$words" \
            '{model: $m, keep_alive: -1, input: ([range($n)] | map("warm") | join(" "))}')"
          if ! curl -sf --connect-timeout 5 --max-time ${toString cfg.residentLoadTimeout} \
            -H 'content-type: application/json' -d "$body" "$url/api/embed" >/dev/null; then
            echo "ollama-pull-models: the $words-word warm-up embed for $model failed; the first prompt of that length pays its first-use cost." >&2
            rc=1
          fi
        done
      done
      ${lib.optionalString gpu ''

        # ...and say so, loudly, when they landed on the CPU. That is what a
        # failed GPU discovery looks like from outside: the server starts,
        # answers, loads every model, and runs them ~280x slower. In the
        # 2026-10/11 journal it happened at 4 of 12 server starts, and once
        # lasted 11 days (2026-11-01 to 11-12) before anything noticed.
        # size_vram 0 in /api/ps is the only external sign, so check it here,
        # where a failure lands in `systemctl --user --failed`.
        ps="$(curl -sf --connect-timeout 5 --max-time 10 "$url/api/ps")" || ps='{}'
        for model in "''${resident[@]}"; do
          # /api/ps reports tagged names; a bare name means :latest.
          tagged="$model"
          case "$model" in *:*) ;; *) tagged="$model:latest" ;; esac
          vram="$(jq -r --arg m "$tagged" '[.models[]? | select(.name == $m) | .size_vram] | first // "absent"' <<<"$ps")"
          if [ "$vram" = "absent" ]; then
            echo "ollama-pull-models: $model is not loaded after the warm-up request." >&2
            rc=1
          elif [ "$vram" -eq 0 ]; then
            echo "ollama-pull-models: $model is running on the CPU (size_vram 0): Ollama's GPU discovery failed when the server started. Fix: systemctl --user restart ollama" >&2
            rc=1
          fi
        done
      ''}
      exit "$rc"
    '';
  };
in {
  options.my.ollama = {
    enable = lib.mkEnableOption "the Ollama model server (claude-kg's embedder and local capture model)";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix {};
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix {}";
      description = ''
        The Ollama build to run. Swap in `pkgs.ollama-cuda` to trade a 1.4 GiB
        fetch for a local CUDA compile; see package.nix for the measurements
        behind the default.
      '';
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Address the server binds. Loopback on purpose: this box is reachable
        from the LAN and through a Cloudflare tunnel, and an Ollama with no
        authentication must not be either.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 11434;
      description = "Port the server binds. claude-kg's OLLAMA_URL default must agree with this.";
    };

    modelsDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.local/share/ollama/models";
      defaultText = lib.literalExpression ''"''${config.home.homeDirectory}/.local/share/ollama/models"'';
      description = ''
        Where model blobs live. Under $HOME rather than the vendor's
        /usr/share/ollama, because this is a systemd USER unit: home-manager
        cannot write /etc/systemd/system, and a user-owned store is what makes
        the models survive as ordinary user data.

        MIGRATION: the existing 15 GiB vendor store is at
        /usr/share/ollama/.ollama/models, owned by the `ollama` system user and
        not writable by gfoster. Either let this re-pull (my.ollama.models is
        pulled automatically; the rest on demand), or hand the old store over
        with `sudo chown -R gfoster:gfoster /usr/share/ollama/.ollama` and point
        this option at it. Both are one-time root actions and neither is done
        by activation.
      '';
    };

    driverLibraryPath = lib.mkOption {
      type = lib.types.str;
      default = "/usr/lib/wsl/lib";
      description = ''
        Directory holding the host's GPU driver libraries (libcuda.so.1). Not a
        nix store path and it cannot be one: the userspace driver has to match
        the kernel one, so it comes from the host. WSL2 publishes it here;
        package.nix correspondingly ignores libcuda.so.1 at autoPatchelf time.
        Set to "" on a machine with no GPU -- the bundle falls back to its CPU
        runners.
      '';
    };

    gpuLibrary = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum ["cuda_v12" "cuda_v13"]);
      default = "cuda_v12";
      description = ''
        The ONE GPU runner directory of the bundle Ollama may use (exported as
        OLLAMA_LLM_LIBRARY), and the one the unit warms up before starting.
        null restores Ollama's autodetection. Ignored when
        my.ollama.driverLibraryPath is "".

        Why pin, measured on this box (RTX 3090, driver 13.5) with a second
        `ollama serve` on its own port: unpinned, every start probes cuda_v13,
        vulkan and cuda_v12 one after another and then re-verifies both CUDA
        libraries, and nothing -- /api/version included -- answers until that
        finishes: 28-46s per start (8 runs). Each probe also runs under a ~30s
        watchdog, and the probe that goes first after boot is the slow one: of
        the 12 starts in the 2026-10/11 journal, 10 lost at least one CUDA probe
        to it and 4 lost both and came up on the CPU. Which library survived
        was luck -- the live server has run cuda_v12 since the 2026-11-26 boot
        only because cuda_v13 timed out that time. Pinned, there is one probe,
        and the ExecStartPre warm-up has already paid the first-process cost
        outside any watchdog.

        WHICH library: cuda_v12, because it is the one that carries machine
        code for this GPU. The pin first shipped as cuda_v13 on the reasoning
        "newest toolkit, and the driver supports it" -- wrong, and measured
        wrong the same day. Ollama 0.33.2 builds its cuda_v13 libggml-cuda.so
        as PTX ONLY (no SASS for any architecture; read with cuobjdump 13.5
        --list-elf, which lists nothing, and by checks/cuda-fatbin-archs.py),
        while cuda_v12 carries SASS for sm_60..sm_120 including this RTX
        3090's sm_86. PTX has to be JIT-compiled by the driver, kernel by
        kernel, the first time a process launches each one -- and an embedder
        launches a different set for each new input length. Measured with a
        second `ollama serve` on its own port, the same 30 embeds of 1-1421
        tokens (the table is in checks/ollama.nix): on an empty
        CUDA_CACHE_PATH cuda_v13 took 76s to load the embedder and up to 34s
        per embed, 10 of 30 over 1s, nine of them adding files to the JIT
        cache; on a copy of the live ~/.nv/ComputeCache it still JIT-compiled
        3 lengths at 5.1-6.5s each. cuda_v12 loaded in 10-12s, never wrote
        the cache, and ran the same 30 just as fast with the cache disabled
        outright. Live, that JIT was the "most embeds 0.2s, one in five 4s"
        pattern that blew the 6s recall budget. A bigger CUDA_CACHE_MAXSIZE
        (4 GiB) changed nothing -- the cache was not evicting, it simply had
        never seen those kernels -- so the unit sets none. This is why
        my.ollama.cudaArch exists and the guard checks the pinned library has
        SASS for it.

        Set cuda_v13 only for a GPU cuda_v12 has no code for at all (e.g.
        sm_87, sm_103, sm_110, sm_121), and then expect a JIT stall per new
        kernel per cache. checks/ollama.nix asserts the directory exists in
        the bundle, because a pinned name the bundle no longer ships leaves
        Ollama nothing but the CPU.
      '';
    };

    cudaArch = lib.mkOption {
      type = lib.types.strMatching "[0-9]+";
      default = "86";
      example = "89";
      description = ''
        The GPU's compute capability without the dot -- `nvidia-smi
        --query-gpu=compute_cap --format=csv` prints 8.6 for the RTX 3090
        this defaults to, the only GPU host. Not used at run time: it is the
        fact checks/ollama.nix needs to refuse a my.ollama.gpuLibrary whose
        libggml-cuda.so has no SASS (native machine code) for this GPU and
        would therefore be JIT-compiled from PTX on the request path. Change
        it with the GPU.
      '';
    };

    models = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["nomic-embed-text"];
      description = ''
        Models guaranteed present. Defaults to just the embedder, because that
        is the one the recall path cannot degrade without: a graph full of
        entities and no way to embed a query returns nothing. The capture model
        (qwen2.5:7b, 4.7 GiB) is deliberately NOT here -- it is pulled on demand
        and its absence costs a capture, not every prompt.
      '';
    };

    residentModels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["nomic-embed-text"];
      description = ''
        Embedding models loaded as soon as the server answers and pinned in
        memory for good (keep_alive -1). claude-kg's kg_server.py asks for the
        same -1 on every embed, which is what keeps them there; this is what
        makes the very first one warm too.

        Why it matters, from this box's ollama journal for 2026-11: the 274 MiB
        embedder was started 196 times, "llama-server started in" p50 9.4s,
        p90 22s, max 164s (a fresh CUDA process alone costs 2-3s here -- see
        my.ollama.gpuLibrary -- and a load with no model resident first waits
        out a 3s GPU-memory watchdog it cannot meet). The recall
        hook gives the whole round trip 45s, and when it gives up Ollama
        aborts the half-finished load, so the next prompt starts from zero:
        30 of 69 embeds on 2026-11-28 ended in HTTP 499/400 at ~42s. Resident,
        the model holds ~310 MiB of VRAM and answers in 0.13-0.15s.

        Must be pulled, i.e. also listed in my.ollama.models. Embedding models
        only: the load is an /api/embed request.
      '';
    };

    warmupInputWords = lib.mkOption {
      type = lib.types.listOf lib.types.ints.positive;
      default = [13 1800];
      description = ''
        Lengths, in words, of the extra embeds ollama-models sends each
        resident model right after loading it. A fresh runner pays a one-off
        cost the first time it meets some input lengths, even with native GPU
        code (see my.ollama.gpuLibrary). Measured on cuda_v12, 30 embeds of
        1-1421 tokens in a fresh runner, three runs: 3-4 of them took
        1.1-2.6s, always the 19-token one and the 724-1421-token ones, and none wrote
        the JIT cache -- so this is not JIT; which first-time setup it is
        (kernel path change, GPU memory pool growth) was not isolated. After a
        15-token and an 1800-token embed the slowest of the 30 was 0.47s, and
        those two cost ~6.5s once, at boot, where nobody waits on them.

        1800 words of one repeated word is ~1800 tokens, just inside the
        embedder's 2048-token context; a longer input is truncated, so a
        model with a smaller context still gets its largest shape.
        checks/ollama.nix requires one short and one long warm-up embed.
      '';
    };

    residentLoadTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = ''
        Seconds ollama-models waits for each resident model to load. Generous
        on purpose -- the worst cold start in the journal was 164s, and this
        runs at boot where nobody is waiting on it.
      '';
    };

    startupWait = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = "Seconds ollama-models waits for the server to answer /api/version before giving up.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [cfg.package];

    # The server writes here; create it before the unit needs it.
    home.activation.ollamaModelsDir = lib.hm.dag.entryAfter ["writeBoundary"] ''
      ${pkgs.coreutils}/bin/mkdir -p "${cfg.modelsDir}"
    '';

    # systemd.user is Linux-only -- home-manager errors if this is set on a
    # non-Linux host. Gate it the way claude-kg and searxng gate theirs.
    systemd.user = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      services.ollama = {
        Unit = {
          Description = "Ollama model server (claude-kg embedder + local capture model)";
          After = ["network-online.target"];
        };
        Service = {
          Type = "exec";
          # Warm the GPU up before the server probes it. The first CUDA process
          # after boot is the slow one -- cuInit + context creation go through
          # the WSL2 GPU paravirtualisation (dxgkrnl) to the Windows driver,
          # 2-3s even warm (measured with bare libcuda: cuInit 0.5-0.75s,
          # primary context 1.1-1.5s, teardown 0.4s), and far longer cold --
          # and inside `ollama serve`
          # that first process runs under a ~30s watchdog that, at boot, it
          # usually lost (see my.ollama.gpuLibrary). Here it has no watchdog
          # but its own ${toString warmupTimeout}s ceiling, and it always exits 0.
          ExecStartPre = lib.mkIf gpu "${gpuWarmup}/bin/ollama-gpu-warmup";
          # systemd's 90s start timeout covers ExecStartPre; a boot-time
          # warm-up at its ceiling must not get the unit killed.
          TimeoutStartSec = lib.mkIf gpu (warmupTimeout + 60);
          ExecStart = "${cfg.package}/bin/ollama serve";
          Restart = "always";
          RestartSec = 3;

          # The PATH here is EXPLICIT and store-only, and that is the point.
          # The hand-rolled unit this replaces was generated by the vendor
          # script from whatever interactive shell happened to run it, and had
          # frozen a snapshot of that shell's PATH: 65 entries, of which 29 no
          # longer existed -- the whole mise install tree, /Docker/host/bin, and
          # /mnt/c/Users/brona/.local/share/mise/bin. Every one of those is a
          # 9P round trip or a failed stat on each lookup, and none of them was
          # ever needed: `ollama serve` execs nothing but its own runners.
          #
          # LD_LIBRARY_PATH, by contrast, is load-bearing: it is how the
          # bundled CUDA runners find the host's libcuda.so.1, which is
          # deliberately absent from the store (see package.nix).
          Environment =
            [
              "PATH=${lib.makeBinPath [cfg.package pkgs.coreutils]}"
              "HOME=${config.home.homeDirectory}"
              "OLLAMA_HOST=${cfg.host}:${toString cfg.port}"
              "OLLAMA_MODELS=${cfg.modelsDir}"
            ]
            ++ lib.optional (cfg.driverLibraryPath != "")
            "LD_LIBRARY_PATH=${cfg.driverLibraryPath}"
            ++ lib.optional gpu "OLLAMA_LLM_LIBRARY=${cfg.gpuLibrary}";
        };
        Install.WantedBy = ["default.target"];
      };

      # Model provisioning as its own oneshot rather than an activation script.
      # An activation script would have to pull while the server is still the
      # OLD generation's (or not running at all -- home-manager starts changed
      # units AFTER activation), and would block `hms` on a 274 MiB download.
      # As a unit ordered after ollama.service it runs when the server is
      # genuinely up, on boot and after a switch, and its failures land in the
      # journal where they can be read.
      services.ollama-models = {
        Unit = {
          Description = "Ensure the models claude-kg depends on are present";
          After = ["ollama.service"];
          Requires = ["ollama.service"];
        };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          Environment = ["OLLAMA_HOST=${cfg.host}:${toString cfg.port}"];
          ExecStart = "${pullModels}/bin/ollama-pull-models";
        };
        Install.WantedBy = ["default.target"];
      };
    };
  };
}
