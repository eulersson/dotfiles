# TokyoNight Day, plus the message fill that tmux 3.7 needs (see the Theme section of
# tmux.conf).
source-file "$HOME/.dotfiles/themes/tokyonight.nvim/extras/tmux/tokyonight_day.tmux"

set -ga message-style "#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=#a8aecb}"
set -ga message-command-style "#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=#a8aecb}"
