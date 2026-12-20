{
  description = "Iris: a calm, light browser in Rust, on CEF with the proprietary codecs, with #tags and @containers";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f system nixpkgs.legacyPackages.${system});

      # CEF 158 built from source with proprietary_codecs=true and
      # ffmpeg_branding=Chrome (H.264, AAC, HEVC): github.com/anomalyco/cef-builds.
      # The version is the one the `cef` crate (158.1.1+158.0.7) is built against.
      cefVersion = "158.0.7+g8900448+chromium-158.0.8127.108";
      cefArchives = {
        x86_64-linux = { platform = "linux64"; sha256 = "660cb52d5e8436c417173f503ef0ad0ebbb68bac2bd95da28665da672d2d6ff8"; };
        aarch64-linux = { platform = "linuxarm64"; sha256 = "becf50f97fd538018ef78ff1e33b6dd9e722b2fcb2f36456a065bed683e1b5e1"; };
      };

      # what libcef.so links, and what CEF's GPU process and Chromium's
      # Wayland/X11 layers open at run time
      cefLibs = pkgs: with pkgs; [
        glib nss nspr atk at-spi2-atk at-spi2-core dbus cups expat libdrm libgbm
        libxkbcommon cairo pango udev alsa-lib
        libx11 libxcomposite libxdamage libxext libxfixes libxrandr libxcb
        libGL vulkan-loader
      ];

      # what iced (winit, wgpu) opens at run time
      uiLibs = pkgs: with pkgs; [
        wayland libxkbcommon libGL vulkan-loader fontconfig
        libx11 libxcursor libxi libxrandr
      ];

      cefFor = system: pkgs:
        let a = cefArchives.${system}; name = "cef_binary_${cefVersion}_${a.platform}_minimal"; in
        pkgs.stdenv.mkDerivation {
          pname = "cef-codecs";
          version = cefVersion;
          src = pkgs.fetchurl {
            url = "https://github.com/anomalyco/cef-builds/releases/download/${cefVersion}/${name}.tar.bz2";
            inherit (a) sha256;
          };
          nativeBuildInputs = [ pkgs.autoPatchelfHook ];
          buildInputs = cefLibs pkgs ++ [ pkgs.stdenv.cc.cc.lib ];
          dontConfigure = true;
          dontBuild = true;
          # the layout the cef crate expects at CEF_PATH: Release and
          # Resources together, with the headers and the wrapper's sources
          installPhase = ''
            runHook preInstall
            mkdir -p $out
            cp -r Release/. $out/
            cp -r Resources/. $out/
            cp -r include cmake libcef_dll CMakeLists.txt $out/
            cp CREDITS.html LICENSE.txt $out/ 2>/dev/null || true
            printf '{"type":"minimal","name":"%s.tar.bz2","sha1":""}' "${name}" > $out/archive.json
            rm -f $out/chrome-sandbox
            runHook postInstall
          '';
          meta = {
            description = "Chromium Embedded Framework with the proprietary codecs";
            homepage = "https://github.com/anomalyco/cef-builds";
            license = pkgs.lib.licenses.bsd3;
            sourceProvenance = [ pkgs.lib.sourceTypes.binaryNativeCode ];
            platforms = [ system ];
          };
        };

      irisFor = system: pkgs:
        let cef = cefFor system pkgs; in
        pkgs.rustPlatform.buildRustPackage {
          pname = "iris";
          version = (builtins.fromTOML (builtins.readFile ./browser/Cargo.toml)).package.version;
          src = ./browser;
          cargoLock.lockFile = ./browser/Cargo.lock;

          # cef-dll-sys builds CEF's C++ wrapper with cmake and ninja
          nativeBuildInputs = with pkgs; [ cmake ninja pkg-config autoPatchelfHook makeWrapper ];
          buildInputs = cefLibs pkgs ++ uiLibs pkgs;
          dontUseCmakeConfigure = true;
          dontUseNinjaBuild = true;
          dontUseNinjaInstall = true;
          dontUseNinjaCheck = true;
          CEF_PATH = "${cef}";

          # build the crates' own copies of SQLite (rusqlite "bundled") and
          # AWS-LC (only a build dependency of cef-dll-sys) instead of the
          # system libraries nixpkgs' cargo hook would force on them
          dontCargoUseSystemLibs = true;

          # libcef.so and its resources sit next to the binary ($ORIGIN)
          postInstall = ''
            mkdir -p $out/lib/iris $out/share/applications $out/share/icons/hicolor/scalable/apps
            mv $out/bin/iris $out/lib/iris/iris
            cp -r ${cef}/. $out/lib/iris/
            chmod -R u+w $out/lib/iris
            rm -rf $out/lib/iris/include $out/lib/iris/cmake $out/lib/iris/libcef_dll $out/lib/iris/CMakeLists.txt $out/lib/iris/archive.json
            test -f $out/lib/iris/icudtl.dat && test -f $out/lib/iris/libcef.so && test -d $out/lib/iris/locales
            makeWrapper $out/lib/iris/iris $out/bin/iris \
              --prefix LD_LIBRARY_PATH : ${pkgs.lib.makeLibraryPath (uiLibs pkgs)}
            install -m644 ${./browser/packaging/io.github.tulip_labs.Iris.desktop} $out/share/applications/io.github.tulip_labs.Iris.desktop
            install -m644 ${./browser/assets/iris.svg} $out/share/icons/hicolor/scalable/apps/io.github.tulip_labs.Iris.svg
          '';

          meta = {
            description = "A calm, light browser in Rust on CEF, with #tags and @containers";
            homepage = "https://github.com/Tulip-Labs/Iris-Browser";
            license = pkgs.lib.licenses.gpl3Plus;
            mainProgram = "iris";
            platforms = [ system ];
          };
        };
    in
    {
      packages = forAll (system: pkgs: rec {
        cef = cefFor system pkgs;
        iris = irisFor system pkgs;
        default = iris;
        # an FHS environment that runs the CEF binaries unpatched, for
        # `cargo run` against a CEF the cef crate downloads itself
        fhs = pkgs.buildFHSEnv {
          name = "iris-fhs";
          targetPkgs = p: cefLibs p ++ uiLibs p ++ (with p; [ stdenv.cc.cc.lib zlib ]);
          runScript = "bash";
        };
      });

      apps = forAll (system: pkgs: {
        default = { type = "app"; program = "${self.packages.${system}.iris}/bin/iris"; };
      });

      devShells = forAll (system: pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [ cargo rustc clippy rustfmt rust-analyzer cmake ninja pkg-config ];
          buildInputs = cefLibs pkgs ++ uiLibs pkgs;
          CEF_PATH = "${self.packages.${system}.cef}";
          LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath (uiLibs pkgs);
        };
      });

      formatter = forAll (system: pkgs: pkgs.nixfmt);
    };
}
