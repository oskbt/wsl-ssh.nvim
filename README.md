English | [日本語](README.ja.md)

# wsl-ssh.nvim

Makes Neovim's `:connect ssh://host` work on Windows, using the ssh of WSL.

Neovim 0.13 can edit on a remote machine over ssh, but not with the OpenSSH that comes with Windows.
With this plugin, Neovim for Windows runs the ssh in your WSL distribution instead. Neovim itself does not
have to be installed in WSL.

It works in the terminal, and in GUIs that support `:connect`, such as [wingnvim](https://github.com/oskbt/wingnvim).

## Requirements

- Windows, Neovim 0.13 or later
- WSL with the OpenSSH client, and one of `python3`, `socat` or an `nc` that has the option `-U`
- A remote host that meets the requirements in `:help remote-ssh`

Run `:checkhealth wsl-ssh` to check the WSL side.

## Installation

[vim-plug](https://github.com/junegunn/vim-plug):

```vim
Plug 'oskbt/wsl-ssh.nvim'
```

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ 'oskbt/wsl-ssh.nvim', lazy = false }
```

## Usage

```vim
:connect ssh://myhost
:connect ssh://user@192.168.1.100:2222
```

- Keys, `known_hosts` and `~/.ssh/config` are those of WSL. Host names from the WSL `~/.ssh/config` can be
  used after `ssh://`.
- ssh never asks for a password or passphrase, so key authentication has to work without typing anything.
  Check it with `wsl ssh -o BatchMode=yes myhost true`.
- As `:help remote-ssh` describes, Neovim copies your config to the remote host and installs Neovim there if
  needed. It asks first.
- Line ends of the copied `*.vim` files are changed to LF, because CRLF is an error for Neovim on Linux. Your
  local files are not changed.
- If the connection drops while you are editing, the remote Neovim keeps running. Connect again, then use
  `:connect` without an address to pick it and go back to it.

## Settings

Set before `:connect`. These are the defaults:

```lua
vim.g.wsl_ssh = {
  distro = nil,       -- WSL distribution, e.g. 'Ubuntu'. nil: the default one
  command = 'ssh',    -- shell command that runs ssh in WSL
  idle_timeout = 60,  -- seconds until the local Neovim that carries the tunnel exits, once nothing uses it
}
```

## Limitations

- The menu of `:connect` without an address lists the hosts in the Windows `~/.ssh/config`, not those of WSL.
- The plugin replaces parts of a Neovim module that is not a public API (`vim.net._ssh`), so a new version of
  Neovim may break it.

## Tests

With WSL and `python3` in it. A stand-in for ssh is used, so no remote host is needed.

```
nvim --clean --headless -l tests/run.lua
```

## License

MIT. See [LICENSE](LICENSE).
