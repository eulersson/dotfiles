#!/bin/sh
# Set `background_opacity` in kitty.conf to $1, rewrite the `@opacity` suffix
# on every color in `transparent_background_colors` to match, and reload.
# The value has to live in the file: kitty reloads by itself shortly after
# kitty.conf changes (`auto_reload_config`, on by default), which would undo
# an opacity set only at runtime with `kitten @ set-background-opacity`.

opacity="${1:-0.75}"

socket="${KITTY_LISTEN_ON:-}"
sock_path="${socket#unix:}"
if [ -z "$sock_path" ] || [ ! -S "$sock_path" ]; then
  match=$(ls -t /tmp/mykitty-* 2>/dev/null | head -n 1)
  [ -n "$match" ] && socket="unix:$match"
fi

python3 - "$HOME/.config/kitty/kitty.conf" "$opacity" << 'EOF'
import re, sys
path, opa = sys.argv[1], sys.argv[2]
with open(path) as f:
    lines = f.readlines()
token_re = re.compile(r'(#[0-9a-fA-F]{6})(?:@[0-9.]+)?')
for i, line in enumerate(lines):
    if line.startswith('background_opacity'):
        lines[i] = re.sub(r'[0-9.]+', opa, line, count=1)
    elif line.startswith('transparent_background_colors'):
        lines[i] = token_re.sub(lambda m: f'{m.group(1)}@{opa}', line)
with open(path, 'w') as f:
    f.writelines(lines)
EOF

kitten @ --to "$socket" load-config
