# Boot splash (Plymouth): the caster in the PNG next to this file fires the
# NixOS snowflake the way Asuka (GGST) fires a spell cube. The snowflake is a
# 3D line drawing that tumbles like a cube; the two drift apart to the screen
# edges, and the snowflake keeps tumbling. Replaces stylix's Plymouth theme
# but keeps its palette.
{ config, pkgs, ... }:
let
  colors = config.lib.stylix.colors;
  # Plymouth wants colours as three 0..1 numbers
  rgb = base: "${colors."${base}-dec-r"}, ${colors."${base}-dec-g"}, ${colors."${base}-dec-b"}";

  # The images are drawn for a screen this many pixels high (the ThinkPad's);
  # the script scales them to other screens.
  screenHeight = 1200;
  logoFrames = 120; # one full tumble, shown at 25 frames a second

  snowflake = "${pkgs.nixos-icons}/share/icons/hicolor/512x512/apps/nix-snowflake.png";

  theme =
    pkgs.runCommand "plymouth-caster"
      {
        nativeBuildInputs = with pkgs; [
          realesrgan-ncnn-vulkan
          imagemagick
          potrace
          pngquant
          (python3.withPackages (ps: [ ps.pycairo ]))
        ];
      }
      ''
        dir=${placeholder "out"}/share/plymouth/themes/caster
        mkdir -p "$dir"

        # The caster: the sprite upscaled 4x by Real-ESRGAN's anime model (on
        # the CPU, through Mesa's software Vulkan), then scaled to the screen
        VK_ICD_FILENAMES=$(echo ${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.*.json) \
          realesrgan-ncnn-vulkan -i ${./raw-caster-copyright-free.png} -o caster-4x.png \
          -n realesrgan-x4plus-anime -s 4 -m ${pkgs.realesrgan-ncnn-vulkan}/share/models
        magick caster-4x.png -filter Lanczos \
          -resize x${toString (screenHeight * 42 / 100)} "$dir/caster.png"

        # The snowflake: potrace outlines each lambda, snowflake.py extrudes
        # them and draws the tumble, and 16-colour palettes keep it small
        magick ${snowflake} -alpha extract -threshold 50% -negate lambdas.pbm
        potrace --backend geojson --alphamax 0 -o lambdas.json lambdas.pbm
        python3 ${./snowflake.py} lambdas.json "$dir" \
          ${toString (screenHeight * 26 / 100)} ${toString logoFrames} ${colors.base05}
        pngquant --force --ext .png --speed 1 --strip 16 "$dir"/logo-*.png

        cp ${
          pkgs.replaceVars ./splash.script {
            inherit screenHeight logoFrames;
            background = rgb "base00";
            foreground = rgb "base05";
          }
        } "$dir/caster.script"

        cat > "$dir/caster.plymouth" <<EOF
        [Plymouth Theme]
        Name=Caster
        ModuleName=script

        [script]
        ImageDir=$dir
        ScriptFile=$dir/caster.script
        EOF
      '';
in
{
  stylix.targets.plymouth.enable = false;
  boot.plymouth = {
    theme = "caster";
    themePackages = [ theme ];
  };
}
