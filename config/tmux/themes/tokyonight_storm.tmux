# TokyoNight Storm, plus the message fill that tmux 3.7 needs (see the Theme section of
# tmux.conf).
source-file "$HOME/.dotfiles/themes/tokyonight.nvim/extras/tmux/tokyonight_storm.tmux"

set -ga message-style "#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=#3b4261}"
set -ga message-command-style "#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=#3b4261}"
