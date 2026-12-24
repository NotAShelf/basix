{
  description = "Base16/Base24 schemes for Nix";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs?ref=nixos-unstable";
    flake-compat = {
      url = "github:edolstra/flake-compat";
      flake = false;
    };
  };

  outputs = {nixpkgs, ...}: let
    systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];
    forAllSystems = nixpkgs.lib.genAttrs systems;

    # FWIW this could also be lib.extend but lib.extend itself claims that
    # it should not be used, so we do this instead.
    nixpkgsLib = nixpkgs.lib;
    basixLib = import ./lib.nix {lib = nixpkgsLib;};

    schemeData = {
      base16 = basixLib.evalSchemeData ./json/base16;
      base24 = basixLib.evalSchemeData ./json/base24;
    };

    # The combined collection must not join two different themes at the
    # same install path. Keep the standalone names, and distinguish only
    # colliding Base24 names when generating the combined collection.
    base16Names = map basixLib.mkThemeName (builtins.attrNames schemeData.base16);
    combinedBase24 = let
      entries =
        nixpkgsLib.mapAttrsToList (slug: scheme: {
          name =
            if builtins.elem (basixLib.mkThemeName slug) base16Names
            then "${slug}-base24"
            else slug;
          value = scheme;
        })
        schemeData.base24;
      names = base16Names ++ map (entry: basixLib.mkThemeName entry.name) entries;
    in
      assert nixpkgsLib.assertMsg
      (builtins.length names == builtins.length (nixpkgsLib.unique names))
      "Basix: duplicate theme install names in themes-all";
        builtins.listToAttrs entries;

    pkgsFor = forAllSystems (system: import nixpkgs {inherit system;});

    mkThemeAttrSet = pkgs: schemes: let
      mkGtkTheme = pkgs.callPackage ./packages/gtk/package.nix {inherit basixLib;};
      mkQtctTheme = pkgs.callPackage ./packages/qtct/package.nix {inherit basixLib;};
      mkKvantumTheme = pkgs.callPackage ./packages/kvantum/package.nix {inherit basixLib;};
    in
      nixpkgsLib.mapAttrs (slug: scheme:
        pkgs.symlinkJoin {
          name = "basix-theme-${basixLib.sanitizeSlug slug}";
          paths = [
            (mkGtkTheme {inherit slug scheme;})
            (mkQtctTheme {inherit slug scheme;})
            (mkKvantumTheme {inherit slug scheme;})
          ];
        })
      schemes;

    themePackages = forAllSystems (system: {
      base16 = mkThemeAttrSet pkgsFor.${system} schemeData.base16;
      base24 = mkThemeAttrSet pkgsFor.${system} schemeData.base24;
    });

    packages = forAllSystems (system: let
      pkgs = pkgsFor.${system};
      perSystemThemes = themePackages.${system};
    in {
      # Converts YAML -> JSON
      convert-scheme = pkgs.callPackage ./packages/convert-scheme/package.nix {};

      # Theme collections
      themes-base16 = pkgs.symlinkJoin {
        name = "basix-themes-base16";
        paths = nixpkgsLib.attrValues perSystemThemes.base16;
      };

      themes-base24 = pkgs.symlinkJoin {
        name = "basix-themes-base24";
        paths = nixpkgsLib.attrValues perSystemThemes.base24;
      };

      themes-all = pkgs.symlinkJoin {
        name = "basix-themes-all-${system}";
        paths =
          (nixpkgsLib.attrValues perSystemThemes.base16)
          ++ (nixpkgsLib.attrValues (mkThemeAttrSet pkgs combinedBase24));
      };
    });

    checks = forAllSystems (system: let
      pkgs = pkgsFor.${system};
      themes = themePackages.${system};
      themeCount =
        builtins.length (builtins.attrNames schemeData.base16)
        + builtins.length (builtins.attrNames schemeData.base24);

      checkThemeCollection = pkgs.writeShellApplication {
        name = "check-theme-collection";
        runtimeInputs = [pkgs.coreutils pkgs.diffutils pkgs.findutils];
        runtimeEnv = {
          aggregate = packages.${system}.themes-all;
          expected_count = toString themeCount;
          base16_chalk = themes.base16.chalk;
          base24_chalk = themes.base24.chalk;
          base16_decaf = themes.base16.decaf;
          base24_ayu = themes.base24.ayu;
        };
        text = ''
          # We have to assert the installed files and not the attribute names
          # we used to generate them.
          check_theme() {
            local standalone=$1 original=$2 installed=$3 file
            for file in gtk-2.0/gtkrc gtk-3.0/gtk.css gtk-4.0/gtk.css; do
              cmp "$standalone/share/themes/$original/$file" "$aggregate/share/themes/$installed/$file"
            done
            for file in qt5ct qt6ct; do
              cmp "$standalone/share/$file/colors/$original.conf" "$aggregate/share/$file/colors/$installed.conf"
            done
            for file in kvconfig svg; do
              cmp "$standalone/share/Kvantum/$original/$original.$file" "$aggregate/share/Kvantum/$installed/$installed.$file"
            done
          }

          # The two Chalk palettes really differ, so one cannot stand in for the other.
          # Sad!
          if cmp -s "$base16_chalk/share/themes/Basix-chalk/gtk-3.0/gtk.css" "$base24_chalk/share/themes/Basix-chalk/gtk-3.0/gtk.css"; then
            echo "Expected different Base16 and Base24 Chalk palettes" >&2
            exit 1
          fi

          check_theme "$base16_chalk" Basix-chalk Basix-chalk
          check_theme "$base24_chalk" Basix-chalk Basix-chalk-base24
          # The two styles without collisions keep their existing installation names.
          check_theme "$base16_decaf" Basix-decaf Basix-decaf
          check_theme "$base24_ayu" Basix-ayu Basix-ayu

          for dir in themes Kvantum qt5ct/colors qt6ct/colors; do
            actual_count=$(find "$aggregate/share/$dir" -mindepth 1 -maxdepth 1 -name 'Basix-*' | wc -l)
            if [ "$actual_count" -ne "$expected_count" ]; then
              echo "$dir: expected $expected_count themes, found $actual_count" >&2
              exit 1
            fi
          done
        '';
      };
    in {
      theme-collection =
        pkgs.runCommand "basix-theme-collection-check" {
          nativeBuildInputs = [checkThemeCollection];
        } ''
          check-theme-collection
          touch "$out"
        '';
    });
  in {
    inherit schemeData themePackages packages checks;
    lib = basixLib;
  };
}
