# docker toolbox

日常の開発・検証で「さっと立ち上げて使い捨てる」ための Docker / Podman イメージ集です。
各ディレクトリが 1 イメージに対応し、`make <ディレクトリ名>` で `local/<名前>:latest` としてビルドされます。

## イメージ一覧

| イメージ | ベース | 用途 |
|---|---|---|
| `alp-loop` | alpine | 何もせず起動し続ける。`exec` で入って調査する用 |
| `deb-loop` | debian slim | `alp-loop` の Debian 版（glibc 環境が必要なとき）。tini 入りで `stop` が即終了 |
| `builder` | debian slim | 汎用ビルド環境（C/C++, CMake/Ninja/Meson, autotools, Python, ccache）。ターゲットで Go / Rust / Node を追加 |
| `nettools` | alpine | ネットワーク調査（dig, tcpdump, tshark, nmap, mtr, iperf3, socat, curl ...） |
| `toolbox` | alpine | 日常 CLI（ripgrep, fd, jq, yq, fzf, bat, git, shellcheck ...） |
| `dbclients` | alpine | DB クライアント（psql, mariadb, redis-cli(valkey), sqlite3） |
| `http-serve` | alpine | ディレクトリを静的配信（darkhttpd） |
| `http-echo` | python | 受け取ったリクエストを JSON で返す。リバースプロキシ・LB の検証用 |
| `sshd` | alpine | 公開鍵認証のみの使い捨て SSH ターゲット（Ansible / rsync の検証用） |
| `compose/devstack` | — | PostgreSQL / Valkey / Mailpit の開発用バックエンド一式 |

## 使い方

```sh
make              # 一覧表示
make build        # 全イメージをビルド
make nettools     # 個別ビルド
make test         # ビルド + スモークテスト
make lint         # hadolint + shellcheck（コンテナで実行）
```

`docker` / `podman` は自動判別します（`make RUNTIME=podman ...` で明示可）。

### bin/drun — カレントディレクトリでツールを実行

```sh
export PATH="$PWD/bin:$PATH"
drun toolbox rg TODO                      # $PWD を /work にマウントして実行
drun builder bash -c 'cmake -B build && cmake --build build'
DRUN_ARGS="-p 8080:8080" drun http-echo
```

- 作成されるファイルはホストユーザー所有になります（podman: `--userns=keep-id` / docker: `--user UID:GID`）。
- `drun <name>` は `local/<name>:latest` に展開されます。

### alp-loop / deb-loop

```sh
docker run -d --name sandbox local/alp-loop
docker exec -it sandbox sh
```

### builder

| ターゲット | 内容 | ビルド | タグ |
|---|---|---|---|
| base | C/C++ ツールチェーン一式 | `make builder` | `local/builder:latest` |
| go | base + Go | `make builder-go` | `local/builder:go` |
| rust | base + Rust (rustup) | `make builder-rust` | `local/builder:rust` |
| node | base + Node.js LTS + corepack | `make builder-node` | `local/builder:node` |
| full | 全部入り | `make builder-full` | `local/builder:full` |

- コンテナ内ユーザー `builder` の UID/GID はビルド時のホストユーザーに合わせます。
- キャッシュは `/cache`（ccache, Go, npm）にまとまっているので、ボリュームを当てると再ビルドが速くなります。

```sh
DRUN_ARGS="-v builder-cache:/cache" drun local/builder:full make
```

- バージョンは build-arg で変更可能: `GO_VERSION`, `RUST_TOOLCHAIN`, `NODE_MAJOR`, `DEBIAN_TAG`

### nettools

他コンテナのネットワーク名前空間に入って調査できます。

```sh
docker run --rm -it --net container:<target> local/nettools
docker run --rm -it --net host --cap-add NET_ADMIN --cap-add NET_RAW local/nettools tcpdump -i any port 53
```

### http-serve / http-echo

```sh
docker run --rm -p 8080:8080 -v "$PWD":/srv:ro local/http-serve
docker run --rm -p 8080:8080 local/http-echo
curl -H 'X-Test: 1' 'localhost:8080/foo?bar=1'   # リクエスト内容が JSON で返る
curl -i localhost:8080/status/503                # 任意のステータスを返す
```

### sshd

```sh
docker run -d --name sshd -p 2222:22 -e AUTHORIZED_KEYS="$(cat ~/.ssh/id_ed25519.pub)" local/sshd
ssh -p 2222 -o StrictHostKeyChecking=no user@localhost
```

- ユーザー `user`（パスワードなし sudo 可）、パスワード認証は無効。
- ホスト鍵はコンテナ起動ごとに生成され、イメージには含まれません。
- python3 / rsync 入りなので Ansible のターゲットとしてそのまま使えます。

### compose/devstack

```sh
cd compose/devstack
cp .env.example .env
docker compose up -d                 # 全部
docker compose up -d postgres        # 一部だけ
```

| サービス | 接続先 |
|---|---|
| PostgreSQL | `postgres://dev:dev@localhost:5432/dev` |
| Valkey (Redis 互換) | `redis://localhost:6379` |
| Mailpit | SMTP `localhost:1025` / Web UI http://localhost:8025 |

ポートは既定で `127.0.0.1` のみにバインドされます。

## イメージの追加

1. `<name>/Dockerfile` を作る（Makefile が自動で認識）
2. `tests/smoke.sh` に `t_<name>()` を追加
3. README の一覧に追記

## 参考にした OSS

- [nicolaka/netshoot](https://github.com/nicolaka/netshoot) — ネットワーク調査コンテナ
- [traefik/whoami](https://github.com/traefik/whoami), [mendhak/http-https-echo](https://github.com/mendhak/docker-http-https-echo) — echo サーバー
- [linuxserver/openssh-server](https://github.com/linuxserver/docker-openssh-server) — SSH ターゲット
- [devcontainers/images](https://github.com/devcontainers/images) — UID を合わせた開発用イメージ

上記のコードは含まず、構成のアイデアのみ参考にしています。

## License

[MIT](LICENSE)
