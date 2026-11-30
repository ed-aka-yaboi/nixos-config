{
  programs.ghostty = {
    enable = true;
    enableBashIntegration = true;
    settings = {
      cursor-style = "bar";
      app-notifications = "no-clipboard-copy";
      # Ignore OSC 9;4 progress reports. Claude Code >= 2.1.332 re-sends an
      # indeterminate one every 5 s in Ghostty, which keeps a bouncing blue
      # bar flickering along the top edge of the window for whole turns.
      progress-style = false;
    };
  };
}
