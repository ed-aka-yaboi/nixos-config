# Firefox coloured by stylix. A userChrome.css sets the CSS variables a Firefox
# theme would set (tabs, toolbar, URL bar, menus, sidebar) from the stylix
# palette, and stylix colours reader view. Fonts are left alone.
#
# Not stylix's colorTheme (the Firefox Color extension): home-manager can only
# configure that by switching every extension's storage back to the legacy
# JSON backend, which would make the existing extensions lose their settings.
{ config, lib, ... }:
let
  c = config.lib.stylix.colors.withHashtag;

  # Firefox theme property -> CSS variable, as mapped by Firefox 159's
  # LightweightThemeConsumer.sys.mjs and ThemeVariableMap.sys.mjs. Colours
  # follow stylix's own Firefox Color theme.
  themeVars = {
    "--lwt-accent-color" = c.base01; # frame: the tab strip
    "--lwt-accent-color-inactive" = c.base00; # frame_inactive
    "--lwt-text-color" = c.base05; # tab_background_text
    "--tab-background-color-selected" = c.base00; # tab_selected
    "--tab-text-color-selected" = c.base05; # tab_text
    "--lwt-tab-line-color" = c.base0D; # tab_line
    "--tab-icon-fill-loading" = c.base05; # tab_loading
    "--lwt-background-tab-separator-color" = c.base0D; # tab_background_separator
    "--toolbar-background-color" = c.base00; # toolbar
    "--toolbar-text-color" = c.base05; # toolbar_text
    "--toolbarbutton-icon-fill" = c.base05; # icons
    "--toolbarbutton-icon-fill-attention" = c.base0D; # icons_attention
    "--toolbarbutton-background-color-active" = c.base04; # button_background_active
    "--toolbarseparator-color" = c.base0D; # toolbar_vertical_separator
    "--chrome-content-separator-color" = c.base00; # toolbar_bottom_separator
    "--toolbar-field-background-color" = c.base02; # toolbar_field: the URL bar
    "--toolbar-field-text-color" = c.base05; # toolbar_field_text
    "--toolbar-field-border-color" = c.base00; # toolbar_field_border
    "--toolbar-field-background-color-focus" = c.base00; # toolbar_field_focus
    "--toolbar-field-text-color-focus" = c.base05; # toolbar_field_text_focus
    "--toolbar-field-border-color-focus" = c.base0D; # toolbar_field_border_focus
    "--lwt-toolbar-field-highlight" = c.base0D; # toolbar_field_highlight
    "--lwt-toolbar-field-highlight-text" = c.base00; # toolbar_field_highlight_text
    "--urlbarview-background-color-selected" = c.base04; # popup_highlight
    "--urlbarview-text-color-selected" = c.base05; # popup_highlight_text
    "--panel-background-color" = c.base00; # popup
    "--panel-text-color" = c.base05; # popup_text
    "--panel-border-color" = c.base0D; # popup_border
    "--sidebar-background-color" = c.base00; # sidebar
    "--sidebar-text-color" = c.base05; # sidebar_text
    "--sidebar-border-color" = c.base0D; # sidebar_border
    "--tabpanel-background-color" = c.base00; # ntp_background: behind loading tabs
  };
in
{
  programs.firefox = {
    enable = true;
    # where the existing profile lives; home-manager's newer default is
    # ~/.config/mozilla/firefox
    configPath = ".mozilla/firefox";
    profiles.default = {
      # the existing profile, so its bookmarks, logins and extensions stay
      path = "9zgkpn6m.default";
      isDefault = true;
      settings."toolkit.legacyUserProfileCustomizations.stylesheets" = true; # load userChrome.css
      # !important in the user sheet beats the inline values an active theme sets
      userChrome = ''
        :root {
        ${lib.concatStrings (lib.mapAttrsToList (var: colour: "  ${var}: ${colour} !important;\n") themeVars)}}
      '';
    };
  };

  stylix.targets.firefox = {
    profileNames = [ "default" ];
    fonts.enable = false;
  };
}
