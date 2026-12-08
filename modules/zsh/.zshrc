[[ -r "$HOME/.local/bin/env" ]] && source "$HOME/.local/bin/env"
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

export ZSH="$HOME/.oh-my-zsh"

ZSH_THEME="robbyrussell"

plugins=(git zsh-autosuggestions)

[[ -r "$ZSH/oh-my-zsh.sh" ]] && source "$ZSH/oh-my-zsh.sh"

[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh
for highlighting in \
  /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh \
  /home/linuxbrew/.linuxbrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh \
  /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh; do
  if [[ -r "$highlighting" ]]; then
    source "$highlighting"
    break
  fi
done
unset highlighting

# Shared with Omarchy's bash: env, aliases and functions.
for config in "$HOME/.config/shell/"*.sh(N); do
  source "$config"
done
unset config

if command -v fzf >/dev/null; then
  source <(fzf --zsh)
fi

if command -v zoxide >/dev/null; then
  eval "$(zoxide init zsh)"
fi

# Initialize try on first use to keep shell startup fast.
if command -v try >/dev/null; then
  try() {
    unfunction try
    eval "$(SHELL=/bin/zsh command try init ~/Projects/tries)"
    try "$@"
  }
fi

# Omarchy's bash defines its own versions of these.
alias ls='eza -lh --group-directories-first --icons=auto'
alias lsa='ls -a'
alias lt='eza --tree --level=2 --long --icons --git'
alias lta='lt -a'
alias n=nvim
alias c='opencode'
alias cx='printf "\033[2J\033[3J\033[H" && claude --dangerously-skip-permissions'
alias cy='codex -s danger-full-access -a never'
alias t='tmux attach || tmux new -s main'

alias os='nvim ~/.zshrc'
alias ss='source ~/.zshrc'

if command -v npm >/dev/null; then
  export NODE_PATH="${NODE_PATH:+$NODE_PATH:}$(npm root -g)"
fi

bindkey -v
if zle -l | command grep -qx autosuggest-accept; then
  bindkey ^F autosuggest-accept
fi

if command -v mise >/dev/null; then
  eval "$(mise activate zsh)"
fi

for config in "$HOME/.config/zsh/"*.zsh(N); do
  source "$config"
done
unset config

# User-local binaries (~/.local/bin)
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac

# gws CLI: `gws --work ...` = VNU account, `gws --dytech ...` = anhphung@dytechlab.com
gws() {
  if [[ "$1" == "--work" ]]; then
    shift
    GOOGLE_WORKSPACE_CLI_CONFIG_DIR=~/.config/gws-work \
    GOOGLE_WORKSPACE_CLI_KEYRING_BACKEND=file command gws "$@"
  elif [[ "$1" == "--dytech" ]]; then
    shift
    GOOGLE_WORKSPACE_CLI_CONFIG_DIR=~/.config/gws-dytech \
    GOOGLE_WORKSPACE_CLI_KEYRING_BACKEND=file command gws "$@"
  else
    command gws "$@"
  fi
}
