{ config, pkgs, ... }:

{
  programs.zsh = {
    enable = pkgs.lib.mkForce true;
    enableCompletion = pkgs.lib.mkForce true;
    autosuggestions.enable = pkgs.lib.mkForce true;
    syntaxHighlighting.enable = pkgs.lib.mkForce true;
    enableLsColors = pkgs.lib.mkForce true;
    histSize = 30000;
    ohMyZsh = {
      enable = pkgs.lib.mkForce true;
      plugins = [ "git" "sudo" ];
    };
    promptInit = ''
      source ${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme
      [[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh
    '';
  };

  programs.command-not-found.enable = pkgs.lib.mkForce false;

  programs.nix-index = {
    enable = pkgs.lib.mkForce true;
    enableZshIntegration = pkgs.lib.mkForce true;
  };

  systemd.user.services.nix-index-update = {
    path = [ config.nix.package ];
    environment.NIX_PATH = pkgs.lib.concatStringsSep ":" config.nix.nixPath;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.nix-index}/bin/nix-index";
    };
  };

  systemd.user.timers.nix-index-update = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "weekly";
      Persistent = true;
    };
  };

  fonts.packages = with pkgs; [
    nerd-fonts.meslo-lg
  ];

  users.users."__INSTALL_USER__".shell = pkgs.lib.mkForce pkgs.zsh;
}
