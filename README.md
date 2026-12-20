# figcraft-image

Satu image untuk menjalankan FigCraft di server: `figcraft-server`, web UI, dan MCP headless
yang dibungkus [SuperGateway](https://github.com/supercorp-ai/supergateway) menjadi Streamable HTTP.
Paperclip di Swarm memanggil MCP lewat jaringan internal. Anda mereview hasilnya dari HP lewat web UI.

Image dibangun dari artefak rilis resmi [storytold/figcraft](https://github.com/storytold/figcraft)
dan SuperGateway, diverifikasi dengan `SHA256SUMS` masing-masing rilis, lalu di-push ke GHCR oleh
GitHub Actions.

| | |
|---|---|
| Repo | `github.com/umam006/figcraft-image` (public) |
| Image | `ghcr.io/umam006/figcraft` |
| Port di dalam container | `47900` WebSocket, `8080` web `/app`, `8000` MCP `/mcp` |

## Tag

| Tag | Arti |
|---|---|
| `0.21.0-3` | Versi FigCraft + revisi packaging. Pakai ini di server. |
| `0.21.0` | Packaging terbaru untuk versi itu |
| `0.21` | Versi patch terbaru dari seri 0.21 |
| `latest` | Versi di `figcraft.env` branch `main` |

Versi **di-pin**, tidak diambil `latest` saat build. Server, web UI, dan `figcraft-cli` harus satu versi.
Workflow **check-upstream** mengecek rilis stabil FigCraft setiap hari dan membuka PR. Merge PR =
image baru di-build, diuji, dan di-push. SuperGateway dinaikkan manual di `figcraft.env`.

Naikkan FigCraft manual: `scripts/bump-version.sh 0.22.0`.

## Isi container

Empat proses, diawasi entrypoint. Salah satu mati, container berhenti dan Swarm menjadwalkan ulang.

- `figcraft-server` menyimpan file dan sesi live di volume `/data`. Hanya bisa dihubungi dari dalam container.
- nginx menyajikan web UI di `/app/` dan meneruskan sesi live di `/`.
- Login Google menjaga `/app` dan sesi live. Hanya email di daftar izin yang mendapat cookie. FigCraft 0.21 belum punya akun, jadi nama di editor tetap nama FigCraft.
- SuperGateway menyajikan `figcraft-cli mcp --headless` di `/mcp`, mode stateful, wajib API key.

Sesi headless hanya mengedit memorinya sampai file di-publish atau di-join ke server.
Setelah itu dokumen di server menjadi sumber kebenaran, dan web UI yang membuka file yang sama
melihat perubahan live.

## GitHub

1. Repo public. Push ke `main` memicu workflow **build**.
2. **Settings > Actions > General > Workflow permissions**: *Read and write*, dan centang
   *Allow GitHub Actions to create and approve pull requests*.
3. Setelah push image pertama, buka package `figcraft` di GHCR dan ubah visibility ke **public**,
   supaya node Swarm bisa pull tanpa login. Package baru sering masih private meski repo public.
4. Opsional: secret `BOT_TOKEN` supaya PR bump otomatis ikut menjalankan build.

Jangan taruh API key MCP, client secret Google, daftar email, atau hostname produksi di repo.

## Deploy di Swarm + Traefik

Pakai Traefik yang sudah ada. Tidak ada Caddy.

Satu hostname, misalnya `fig.example.com`:

- `https://fig.example.com/app/` editor, setelah login
- `wss://fig.example.com/` sesi live, cookie login yang sama
- MCP **tidak** dibuka ke Traefik. Paperclip memakai `http://figcraft:8000/mcp` di overlay internal

Service satu replica: `figcraft-server` mengunci direktori data. Port tidak dipublikasikan ke host.

1. Buat overlay internal jika Paperclip belum berbagi jaringan dengan service baru, dan sambungkan
   Paperclip ke overlay itu.
2. Siapkan `.env.deploy` di server (jangan di-commit):

   ```sh
   FIGCRAFT_HOST=fig.example.com
   FIGCRAFT_IMAGE=ghcr.io/umam006/figcraft:0.21.0-3
   FIGCRAFT_MCP_API_KEY=ganti-dengan-kunci-panjang
   FIGCRAFT_GOOGLE_CLIENT_ID=ganti-dengan-client-id
   FIGCRAFT_GOOGLE_CLIENT_SECRET=ganti-dengan-client-secret
   FIGCRAFT_GOOGLE_ALLOWED_EMAILS=anda@example.com,rekan@example.com
   FIGCRAFT_PUBLIC_ORIGIN=https://fig.example.com
   TRAEFIK_NETWORK=traefik
   FIGCRAFT_INTERNAL_NETWORK=nama-overlay-paperclip
   TRAEFIK_ENTRYPOINT=websecure
   TRAEFIK_CERTRESOLVER=letsencrypt
   ```

   Nama jaringan, entrypoint, dan certresolver harus sama dengan Traefik yang sudah jalan.
   `FIGCRAFT_PUBLIC_ORIGIN` tanpa garis miring di akhir. Di Google Cloud, buat OAuth client
   tipe Web dan daftarkan callback `https://fig.example.com/login/google/callback`.
   Untuk uji lokal, tambahkan juga `http://127.0.0.1:18080/login/google/callback`.
   Login web memakai cookie, supaya sesi live tetap jalan di Safari dan HP. FigCraft sendiri
   belum punya akun: yang lolos login dianggap tim, dan nama di editor tetap nama FigCraft.

3. Deploy:

   ```sh
   set -a; . ./figcraft.env; . ./.env.deploy; set +a
   envsubst < docker-stack.example.yml | docker stack deploy -c - figcraft
   ```

4. Di Paperclip, Plugins > MCP server URL: `http://figcraft:8000/mcp`.
   Sign-in: key/token, header `Authorization: Bearer <FIGCRAFT_MCP_API_KEY>`.
   Nama host mengikuti nama service di stack (`figcraft_figcraft` jika DNS overlay memakai
   `stack_service`). Cek dengan `docker service ls`.

5. Dari HP, buka `https://fig.example.com/app/`, lalu masuk dengan akun Google yang ada di daftar izin.
   Halaman masuk ke Home, Online. File yang agen publish muncul di daftar tim.

`team_publish` berarti siapa pun yang menjangkau server kolaborasi bisa publish dan edit.
Karena itu `figcraft-server` tidak dibuka langsung. Traefik hanya sampai ke nginx, dan nginx
meminta login sebelum `/app` atau sesi live. MCP tetap wajib API key dan hanya di overlay internal.

## Alur agen

Setiap sesi MCP mendapat proses `figcraft-cli` sendiri. Satu proses headless punya satu dokumen aktif.

1. Buat atau buka desain.
2. `collab.publish` ke `ws://127.0.0.1:47900/` dari dalam container. URL publik `wss://fig.example.com/`
   dijaga login web, jadi agen di dalam container memakai alamat internal.
   Tunggu `collab.peers` berstatus `live`.
3. Edit. Perubahan tersimpan di server setelah dikonfirmasi.
4. Agen lain, atau sesi MCP berikutnya, `collab.join` dengan edit link file itu.

Root file agen: `/work/designs`. Server yang boleh dijangkau: loopback container dan
`FIGCRAFT_PUBLIC_WS_URL`.

## Env

| Env | Fungsi |
|---|---|
| `FIGCRAFT_MCP_API_KEY` | Wajib. Dikirim Paperclip sebagai Bearer. |
| `FIGCRAFT_GOOGLE_CLIENT_ID` | Wajib. OAuth client ID dari Google Cloud. |
| `FIGCRAFT_GOOGLE_CLIENT_SECRET` | Wajib. OAuth client secret. Jangan di-commit. |
| `FIGCRAFT_GOOGLE_ALLOWED_EMAILS` | Wajib. Email yang boleh masuk, dipisah koma. |
| `FIGCRAFT_PUBLIC_ORIGIN` | Wajib. Origin publik tanpa garis miring akhir, misalnya `https://fig.example.com`. Callback Google dihitung dari nilai ini. |
| `FIGCRAFT_SERVER_URL` | Ditulis ke meta web, tanpa key. Contoh `wss://fig.example.com/`. |
| `FIGCRAFT_WORKSPACE` | `on` (default) membuka workspace server. |
| `FIGCRAFT_PUBLIC_WS_URL` | URL `wss://` publik. Agen di container tetap publish lewat `ws://127.0.0.1:47900/`. |
| `FIGCRAFT_SERVER_*` | Menimpa `server.toml`, misalnya `FIGCRAFT_SERVER_PUBLIC_URL`. |

Volume `/data` wajib persisten: file, link, dan `server.key`. Volume `/work/designs` menyimpan
file kerja agen.

## Backup

`/data` berisi semua file dan kunci server. Cadangkan volume itu secara berkala, dan simpan
salinannya di luar mesin. Isi server tidak terenkripsi di disk; TLS hanya melindungi perjalanan data.

## Uji lokal

Smoke test tidak memanggil Google:

```sh
docker build -t figcraft:dev .
scripts/smoke-test.sh figcraft:dev
```

Smoke test memakai port host `18080` dan `18000`. `/app` dan sesi live menolak permintaan tanpa login.
Uji itu menerbitkan cookie sesi dari secret di dalam container.

Untuk login Google sungguhan, isi `.env` di folder repo. File itu tidak di-commit.
`FIGCRAFT_MCP_API_KEY` sudah bisa diisi dengan `openssl rand -hex 32`.
Yang wajib diisi dari Google Cloud: client ID, client secret, dan email yang boleh masuk.
Callback lokal: `http://127.0.0.1:18080/login/google/callback`.

```sh
scripts/run-local.sh
```

Buka `http://127.0.0.1:18080/app/`. Hentikan `figcraft-local` dulu jika smoke test akan memakai port yang sama.

## Lisensi

FigCraft: MIT OR Apache-2.0. SuperGateway: MIT. Teks lisensi FigCraft ikut di dalam image.
