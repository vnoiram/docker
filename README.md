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
| `http-serve` | caddy | ディレクトリを静的配信（一覧表示あり、`.env` や `.git/` などドットファイルは配信しない） |
| `http-echo` | python | 受け取ったリクエストを JSON で返す。リバースプロキシ・LB の検証用 |
| `sshd` | alpine | 公開鍵認証のみの使い捨て SSH ターゲット（Ansible / rsync の検証用） |
| `secscan` | alpine | push 前チェック（gitleaks, trivy, semgrep, hadolint, shellcheck）を一括実行 |
| `sandbox` | alpine | 信頼できないファイルの調査用（`bin/dsandbox` で隔離実行） |
| `media` | alpine | ffmpeg, ImageMagick, exiftool, mediainfo, 画像最適化 |
| `docs` | debian slim | pandoc + LuaLaTeX（日本語）で Markdown → PDF / docx。`full` で Mermaid も |
| `https-proxy` | caddy | ローカル CA で HTTPS 化するリバースプロキシ |
| `toxiproxy` | alpine | 遅延・切断・帯域制限を注入するプロキシ |

| compose | 内容 |
|---|---|
| `compose/devstack` | PostgreSQL / Valkey / Mailpit |
| `compose/observability` | Prometheus / Loki / Grafana（データソース設定済み） |
| `compose/registry` | ローカル OCI レジストリ |
| `compose/s3` | S3 互換ストレージ（SeaweedFS） |

## 使い方

> ポート公開の例はすべて `127.0.0.1` にバインドしています。LAN に公開する場合は内容を理解したうえで変更してください。

```sh
make              # 一覧表示
make build        # 全イメージをビルド
make nettools     # 個別ビルド
make builder-rust # 複数ターゲットを持つイメージのステージ指定
make test         # CLIテスト + 既定のイメージのビルドとスモークテスト
make test-cli     # ランタイム不要のCLIテスト（Python 3.11+）
make test-all     # CLI・全イメージステージ・全Composeスタックをテスト
make test-compose # compose スタックを起動して疎通確認（別プロジェクト名・別ポートで実行）
make lint         # hadolint + shellcheck（コンテナで実行。バージョンは HADOLINT_VERSION / SHELLCHECK_VERSION で固定）
make scan         # このリポジトリ自体を secscan で検査
make clean        # テストの作業ファイル（tests/.tmp）を削除
```

`docker` / `podman` は自動判別します（`make RUNTIME=podman ...` で明示可）。
テストの作業ファイルは実行ごとに削除されます（調査用に残すなら `KEEP_TMP=1`）。ビルドと Compose の起動ログは `tests/.tmp/logs/` に残ります。
個別のイメージやステージは `./tests/smoke.sh docs-full` のように指定できます。
`kcov` があれば `KCOV=kcov make test-cli` で `drun`・`dsandbox`・`dloop`・`md2pdf`・`secscan` の行カバレッジを測れます。レポートは `tests/.tmp/cli-coverage-*/kcov-merged/` に出力されます。

### bin/drun — カレントディレクトリでツールを実行

```sh
export PATH="$PWD/bin:$PATH"
drun toolbox rg TODO                      # $PWD を /work にマウントして実行
drun builder bash -c 'cmake -B build && cmake --build build'
DRUN_ARGS="-p 127.0.0.1:8080:8080" drun http-echo
```

- 作成されるファイルはホストユーザー所有になります（podman: `--userns=keep-id` / docker: `--user UID:GID`）。
- `drun <name>` は `local/<name>:latest` に展開されます（接頭辞は `DRUN_PREFIX` で変更可）。ローカルに無いイメージを pull することはありません。
- `DRUN_ARGS` は空白でのみ分割されます（引用符は解釈せず、`*` などのグロブも展開しません）。空白を含む値は渡せません。

### alp-loop / deb-loop

```sh
docker run -d --name debug local/alp-loop
docker exec -it debug sh
```

### bin/dloop — 既存コンテナを調査用に複製

```sh
bin/dloop app                              # app-debug を起動
docker exec -it app-debug /bin/sh
bin/dloop --image local/http-echo:latest echo-debug
```

- コンテナ名または ID を指定すると、起動中・停止済みどちらでも書き込み層をスナップショットに保存します。起動中の元コンテナは保存中だけ一時停止します。
- 調査用コピーは `sleep infinity` で待機します。元の起動コマンドとヘルスチェックは実行されません。既存のマウント、マウント先のデータ、ポート公開は引き継ぎません。イメージに `VOLUME` 宣言がある場合は新しいボリュームが作られます。
- ローカルにある Linux イメージが対象です。イメージ内の `sleep` が `infinity` に対応している必要があります。上の例で入るには `/bin/sh` も必要です。Podman を使う場合は `RUNTIME=podman bin/dloop app` として、以降の操作にも `podman` を使います。
- 調査後は `docker rm -fv app-debug` でコピーとその匿名ボリュームを削除できます。コンテナから作ったスナップショットが不要なら、実行時に表示された ID を `docker image rm <ID>` に渡します。

### builder

| ターゲット | 内容 | ビルド | タグ |
|---|---|---|---|
| base | C/C++ ツールチェーン一式 | `make builder` | `local/builder:latest` |
| go | base + Go | `make builder-go` | `local/builder:go` |
| rust | base + Rust (rustup) | `make builder-rust` | `local/builder:rust` |
| node | base + Node.js LTS + corepack | `make builder-node` | `local/builder:node` |
| full | 全部入り | `make builder-full` | `local/builder:full` |
| win | base + MinGW-w64（Windows x86_64 向けクロスコンパイル） | `make builder-win` | `local/builder:win` |

- コンテナ内ユーザー `builder` の UID/GID はビルド時のホストユーザーに合わせます（root でビルドした場合は 1000）。
- キャッシュは `/cache`（ccache, Go, npm）にまとまっているので、ボリュームを当てると再ビルドが速くなります。

```sh
DRUN_ARGS="-v builder-cache:/cache" drun local/builder:full make
```

- バージョンは build-arg で変更可能: `GO_VERSION`, `RUST_TOOLCHAIN`, `NODE_MAJOR`, `DEBIAN_TAG`
- `win` は `CMAKE_TOOLCHAIN_FILE` 設定済みなので、普通に `cmake` するだけで静的リンクの `.exe` ができます（DLL 不要）。

```sh
drun local/builder:win bash -c 'cmake -B build -G Ninja && cmake --build build'   # -> build/*.exe
```

### nettools

他コンテナのネットワーク名前空間に入って調査できます。

```sh
docker run --rm -it --net container:<target> local/nettools
docker run --rm -it --net host --cap-add NET_ADMIN --cap-add NET_RAW local/nettools tcpdump -i any port 53
```

### http-serve / http-echo

```sh
docker run --rm -p 127.0.0.1:8080:8080 -v "$PWD":/srv:ro local/http-serve
docker run --rm -p 127.0.0.1:8080:8080 local/http-echo
curl -H 'X-Test: 1' 'localhost:8080/foo?bar=1'   # リクエスト内容が JSON で返る
curl -i localhost:8080/status/503                # 任意のステータスを返す
```

### sshd

```sh
docker run -d --name sshd -p 127.0.0.1:2222:22 -e AUTHORIZED_KEYS="$(cat ~/.ssh/id_ed25519.pub)" local/sshd
ssh -p 2222 -o StrictHostKeyChecking=no user@localhost
```

- ユーザー `user`（パスワードなし sudo 可）、パスワード認証は無効。
- ホスト鍵はコンテナ起動ごとに生成され、イメージには含まれません。
- python3 / rsync 入りなので Ansible のターゲットとしてそのまま使えます。

### secscan

```sh
drun secscan                          # $PWD を全スキャナで検査（終了コード 1 = 指摘あり）
drun secscan --only gitleaks,trivy    # 一部だけ
drun secscan --offline                # ネットワーク不要なものだけ
DRUN_ARGS="-v secscan-cache:/cache" drun secscan   # trivy DB 等をキャッシュ
```

- git 管理下では `.gitignore` 対象を除外し、gitleaks は履歴全体を検査します。
- 抑制は各ツール標準のファイルで行います（`.gitleaksignore`, `.trivyignore`, `.semgrepignore`, `.hadolint.yaml`, `.shellcheckrc`）。semgrep のルール除外は `SEMGREP_EXCLUDE_RULES`。

### sandbox / bin/dsandbox

```sh
dsandbox suspicious.zip                         # /input に読み取り専用で置いて bash
dsandbox -o ./extracted suspicious.zip 7z x -o/out /input/suspicious.zip
dsandbox ./downloaded-repo rg -n 'curl|base64|eval'
```

- ネットワークなし、ルート FS 読み取り専用、capability 全削除、no-new-privileges、pids / メモリ / CPU 制限、`/tmp` は noexec。
- 書き込みできるのは `-o` で指定した `/out` のみ。
- 既定の制限はメモリ 1g（`-m` で変更）、CPU 2（ホストの CPU 数が少なければその数）。別イメージは `-i` で指定。
- 中身: file, strings/objdump/readelf, xxd, 7zip, unzip, cabextract, yara, exiftool, python3, ripgrep, jq
- コンテナ隔離はカーネルを共有します。マルウェア本体の実行解析には VM を使ってください。

### media

```sh
drun media ffmpeg -ss 00:01:00 -to 00:01:30 -i in.mp4 -c copy clip.mp4   # 無劣化切り出し
drun media ffmpeg -i in.mp4 -vf "crop=ih*9/16:ih,scale=1080:1920" -c:a copy short.mp4
drun media magick mogrify -format webp -quality 85 *.png
drun media exiftool -all= -overwrite_original *.jpg                     # メタデータ（位置情報等）削除
```

### docs

```sh
drun docs md2pdf README.md                         # -> README.pdf（Noto CJK, ltjsarticle）
drun docs md2pdf spec.md out.pdf --toc
drun docs pandoc spec.md -o spec.docx
make docs-full && drun local/docs:full mmdc -i flow.mmd -o flow.svg
```

フォントは `MD2PDF_CJK_FONT` / `MD2PDF_CJK_SANS_FONT` で変更できます。

### https-proxy

```sh
docker run -d --name https-proxy -p 127.0.0.1:8443:8443 -p 127.0.0.1:8080:8080 \
  -e UPSTREAM=http://host.containers.internal:3000 local/https-proxy   # docker は host.docker.internal
docker cp https-proxy:/data/caddy/pki/authorities/local/root.crt .     # これを信頼ストアへ
curl --cacert root.crt https://localhost:8443/
```

- `SITE_ADDRESS`（既定 `localhost`、カンマ区切りで複数可）の証明書をローカル CA で発行します。
- 再起動しても同じ CA を使うには `/data` にボリュームを当ててください。

### toxiproxy

```sh
docker run -d --name toxi -p 127.0.0.1:8474:8474 -p 127.0.0.1:15432:15432 local/toxiproxy
docker exec toxi toxiproxy-cli create -l 0.0.0.0:15432 -u host.containers.internal:5432 pg
docker exec toxi toxiproxy-cli toxic add -t latency -a latency=300 -a jitter=100 pg
docker exec toxi toxiproxy-cli toggle pg                                # 切断/復帰
```

起動時に読み込む設定は `/config/toxiproxy.json` をマウントして差し替えられます。
API（8474）は任意の宛先へのプロキシを作れるため、`127.0.0.1` 以外に公開しないでください。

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

### compose/observability

```sh
cd compose/observability && docker compose up -d
```

| サービス | 接続先 |
|---|---|
| Grafana | http://localhost:3000（ログイン不要。localhost 専用） |
| Prometheus | http://localhost:9090（remote-write / OTLP 受信有効） |
| Loki | push: `http://localhost:3100/loki/api/v1/push` |

アプリのメトリクスは `prometheus/prometheus.yml` にジョブを追加し、`curl -X POST localhost:9090/-/reload` で反映します。

### compose/registry

```sh
cd compose/registry && docker compose up -d
docker tag local/toolbox localhost:5000/toolbox && docker push localhost:5000/toolbox
podman push --tls-verify=false localhost:5000/toolbox      # podman は HTTP レジストリに明示が必要
```

### compose/s3

```sh
cd compose/s3 && docker compose up -d
AWS_ACCESS_KEY_ID=devaccesskey AWS_SECRET_ACCESS_KEY=devsecretkey-change-me \
  aws --endpoint-url http://localhost:8333 s3 mb s3://test
```

認証情報は `s3.json` の開発用ダミー値です。

### podman で compose を使う場合

docker-compose は API ソケットが必要です: `systemctl --user enable --now podman.socket`

## イメージの追加

1. `<name>/Dockerfile` を作る（Makefile が自動で認識）
2. `tests/smoke.sh` に `t_<name>()` を追加（compose は `tests/compose.sh` に `c_<name>()`）
3. 複数ターゲットなら Makefile の `TARGETS_<name>` / `MULTI` に追加
4. README の一覧に追記

## 参考にした OSS

- [nicolaka/netshoot](https://github.com/nicolaka/netshoot) — ネットワーク調査コンテナ
- [traefik/whoami](https://github.com/traefik/whoami), [mendhak/http-https-echo](https://github.com/mendhak/docker-http-https-echo) — echo サーバー
- [linuxserver/openssh-server](https://github.com/linuxserver/docker-openssh-server) — SSH ターゲット
- [devcontainers/images](https://github.com/devcontainers/images) — UID を合わせた開発用イメージ
- [Shopify/toxiproxy](https://github.com/Shopify/toxiproxy), [Caddy](https://caddyserver.com/), [SeaweedFS](https://github.com/seaweedfs/seaweedfs), [Grafana LGTM](https://github.com/grafana/docker-otel-lgtm) — 上流イメージとして利用 / 構成の参考

上流イメージはそのまま利用しており、各ソフトウェアのライセンスはそれぞれに従います。このリポジトリのコードは独自に書いたものです。

## License

[MIT](LICENSE)
