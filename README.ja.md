[English](README.md) | 日本語

# wsl-ssh.nvim

Windows の Neovim で `:connect ssh://ホスト` を使えるようにします。ssh は WSL のものを使います。

Neovim 0.13 は ssh 越しに別のマシンで編集できますが、Windows 付属の OpenSSH には対応していません。
このプラグインを入れると、Windows の Neovim が代わりに WSL の ssh を実行します。WSL に Neovim を入れる必要は
ありません。

端末でも、[wingnvim](https://github.com/oskbt/wingnvim) のような `:connect` に対応した GUI でも使えます。

## 必要なもの

- Windows と Neovim 0.13 以降
- WSL と、その中の OpenSSH クライアント。加えて `python3`・`socat`・`nc` (`-U` が使えるもの) のどれか
- `:help remote-ssh` の条件を満たす接続先

WSL 側が揃っているかは `:checkhealth wsl-ssh` で確かめられます。

## インストール

[vim-plug](https://github.com/junegunn/vim-plug):

```vim
Plug 'oskbt/wsl-ssh.nvim'
```

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ 'oskbt/wsl-ssh.nvim', lazy = false }
```

## 使い方

```vim
:connect ssh://myhost
:connect ssh://user@192.168.1.100:2222
```

- 鍵・`known_hosts`・`~/.ssh/config` は WSL のものを使います。WSL の `~/.ssh/config` に書いたホスト名も
  `ssh://` の後ろに書けます。
- パスワードやパスフレーズは尋ねられないので、何も入力せずに鍵で入れるようにしておいてください。
  `wsl ssh -o BatchMode=yes myhost true` で確かめられます。
- `:help remote-ssh` のとおり、Neovim は設定ファイルを接続先にコピーし、必要なら接続先に Neovim を
  インストールします。その前に確認が出ます。
- コピー先の `*.vim` の改行は LF に直します。CRLF のままだと Linux の Neovim でエラーになるためです。手元の
  ファイルは変えません。
- 編集の途中で回線が切れても、接続先の Neovim は残ります。もう一度つないでから、アドレスなしの `:connect` で
  元の Neovim を選ぶと戻れます。

## 設定

`:connect` の前に設定します。次の値が既定です。

```lua
vim.g.wsl_ssh = {
  distro = nil,       -- WSL のディストリビューション ('Ubuntu' など)。nil なら既定のもの
  command = 'ssh',    -- WSL で ssh を実行するシェルのコマンド
  idle_timeout = 60,  -- トンネルを受け持つ手元の Neovim が、使われなくなってから終了するまでの秒数
}
```

## 制限

- アドレスなしの `:connect` のメニューに出るのは Windows の `~/.ssh/config` のホストで、WSL のものは出ません。
- 公開 API ではない Neovim のモジュール (`vim.net._ssh`) の一部を差し替えているので、Neovim の新しい版で
  動かなくなることがあります。

## テスト

WSL とその中の `python3` が必要です。ssh の代役を使うので、接続先は要りません。

```
nvim --clean --headless -l tests/run.lua
```

## ライセンス

MIT。[LICENSE](LICENSE) を参照してください。
