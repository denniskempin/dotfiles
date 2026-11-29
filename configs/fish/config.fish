# Nix and Homebrew paths are set earlier, in conf.d/00-paths.fish.
# Append user-writable bin dirs at the end so they cannot shadow system or Nix tools.
fish_add_path -P -a -m ~/go/bin
fish_add_path -P -a -m ~/.cargo/bin
fish_add_path -P -a -m ~/.local/bin

# Enable ANSI colors and mouse scrolling in less output
set -gx LESS "-R --mouse"

# Use hx as default editor if not already set
set -q EDITOR; or set -gx EDITOR hx
set -q VISUAL; or set -gx VISUAL $EDITOR
set -q GIT_EDITOR; or set -gx GIT_EDITOR $EDITOR

# Enable true color support on capable terminals
if not contains -- "$TERM" dumb linux
    set -gx COLORTERM truecolor
end

if status is-interactive
    if command -q starship
        starship init fish | source
    end

    if command -q zoxide
        zoxide init fish | source
    end

    if command -q eza
        alias ls="eza"
        alias ll="eza -l"
        alias la="eza -la"
    end

    if command -q batcat
        alias bat="batcat"
    end

    # Universal key bindings (Same key bindings shared with other apps)
    if type -q fzf_configure_bindings
        fzf_configure_bindings --history=\e\cp --process=  # hyper-p: fuzzy search history
    end
    if type -q zi
        bind \e\cf 'zi; commandline -f repaint' # hyper-f: fuzzy search recent directories
    end
    bind \ej 'prevd; commandline -f repaint' # alt-j: Hammerspoon sends it for Back in Ghostty
    bind \ek 'nextd; commandline -f repaint' # alt-k: Hammerspoon sends it for Forward in Ghostty

    # extend 'git push origin' abbreviation for gerrit
    alias gpom="git push origin HEAD:refs/for/main"
    alias gpoc="git push origin HEAD:refs/for/chromeos"

    alias gcob="git checkout --track origin/main -b"

    # git 'uncommit' - along the lines of 'hg uncommit'
    alias guc="git reset HEAD~ && git commit --reuse-message=HEAD@{1} --allow-empty"

    function git_amend_to
        if not git rev-parse --verify '@{u}' >/dev/null 2>&1
            echo 'No upstream branch configured.' >&2
            return 1
        end

        set -l behind (git log 'HEAD..@{u}' --oneline)
        if test -n "$behind"
            echo 'Branch needs to rebase first.' >&2
            return 1
        end

        if git diff --quiet; and git diff --cached --quiet
            echo 'No tracked changes to amend.' >&2
            return 1
        end

        set -l branch (git rev-parse --abbrev-ref HEAD)
        set -l target (git log '@{u}..HEAD' --oneline | fzf | awk '{print $1}')
        if test -z "$target"
            return 1
        end

        echo 'Amending to:'
        echo
        git log -n 1 --color $target
        echo
        echo 'Amending with'
        echo
        git diff
        git diff --cached
        echo

        git stash -q
        or return 1
        if not git checkout -q "$target"
            git stash pop -q
            return 1
        end
        if not git stash apply -q
            echo 'Diff does not apply cleanly. Reverting.' >&2
            git checkout -fq "$branch"
            git stash pop -q
            return 1
        end

        if git commit --amend -a --no-edit; and git rebase --onto HEAD $target $branch
            git stash drop -q
        else
            echo 'Amend or rebase failed; backup stash was preserved.' >&2
            return 1
        end
    end

    alias gat="git_amend_to"

    if command -q direnv; and test (uname -s) != Darwin
        direnv hook fish | source
    end

    if string match -q -- vscode "$TERM_PROGRAM"; and command -q code
        source (code --locate-shell-integration-path fish)
    end

    if test -f ~/.config/op/plugins.sh
        source ~/.config/op/plugins.sh
    end
end
