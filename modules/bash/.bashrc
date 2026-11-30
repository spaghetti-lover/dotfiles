# Omarchy environment must also load in non-interactive shells.
[[ -r /usr/share/omarchy/default/bash/env-bootstrap ]] && source /usr/share/omarchy/default/bash/env-bootstrap

[[ $- != *i* ]] && return

source "$OMARCHY_PATH/default/bash/rc"

[[ -r "$HOME/.local/bin/env" ]] && source "$HOME/.local/bin/env"
if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
  eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
fi
[[ -r "$HOME/.pandora_env/activate" ]] && source "$HOME/.pandora_env/activate"

# Shared with macOS zsh: env, aliases and functions.
for config in "$HOME/.config/shell/"*.sh; do
  [[ -r "$config" ]] && source "$config"
done
unset config

# Hermes Agent command
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
