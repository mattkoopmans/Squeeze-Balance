# Squeeze-Balance

A **Lyrion Music Server (LMS)** plugin for fine-grained per-player left/right stereo balance control, operating directly on SlimProto `audg` per-channel gain frames with **no transcoding** and **zero rebuffering**.

## Why Squeeze-Balance?

Lyrion Music Server includes a basic built-in balance setting (`-25..+25`, linear amplitude only), buried inside *Extra Settings → Audio* with no CLI/JSON-RPC API, no Material Skin quick-menu slider, and no channel mute testing.

**Squeeze-Balance** builds on LMS's native SlimProto per-channel gain (`audg`) mechanism to provide:

- **Fine `-100` to `+100` scale** (`-100` = Full Left, `0` = Center, `+100` = Full Right) with exact unity `0.0 dB` headroom on the dominant channel (no digital clipping) and exact silence at `±100`.
- **Selectable attenuation curves** per player (with server-wide defaults):
  - **Logarithmic (dB-linear)** — smooth perceptual taper with configurable maximum attenuation (`6–96 dB`, default `36 dB`) before full mute at `±100`.
  - **Constant power (cosine)** — `cos((π/2) · t)` panning law.
  - **Linear amplitude** — `1 - t` amplitude taper.
- **Bit-identical passthrough** when centered (`0`) with no channel muted, and **mute safety** (never unmutes a muted player).
- **Double-attenuation protection** — recovers symmetric base gain from `audg` frames and automatically resets any stale built-in LMS `balance` offset to `0` when active.
- **Optional Fixed Volume override** — respects Fixed 100% / bit-perfect output (`digitalVolumeControl = 0`) by default, with an opt-in per-player override that keeps the dominant channel at exact unity (`65536`) while attenuating the opposite channel.
- **Channel mute testing** — mute Left or Right individually to verify speaker wiring and room balance.
- **Wide player support** — works with Squeezelite, Squeezebox2/3/Classic, Transporter, Receiver, SqueezePlay/Touch/Radio/Controller, and SqueezeSlave (Boom is excluded).
- **Material Skin & Jive UI integration** — registers under `settingsPlayer` (pinnable in Material Skin!) and `settings` with an interactive slider, live L/R dB readout, quick shift/center buttons, curve selector, and mute test radio items.
- **Default & Material Skin Player Settings page** — range slider, numeric input, live dB/% readout, quick nudge buttons (`Full L`, `-10`, `-1`, `Center`, `+1`, `+10`, `Full R`), and debounced real-time JSON-RPC live preview.
- **Complete CLI & JSON-RPC API** — including a `mixer balance` alias compatible with standard LMS remote workflows and Home Assistant.

> **Naming note:** The repository and display name are `Squeeze-Balance`. Because Perl packages cannot contain hyphens and LMS requires `<plugin name>` and directory name to match `Plugins::<Name>::Plugin`, the plugin folder and package name are `SqueezeBalance` (`Plugins::SqueezeBalance::Plugin`).

## Compatibility

- **Lyrion Music Server (LMS):** 7.9, 8.x, 9.x (any Perl 5.x runtime with core modules only)
- **Players:** Squeezelite, Squeezebox Classic / SB2 / SB3, Transporter, Receiver, SqueezePlay (Touch, Radio, Controller), SqueezeSlave (Squeezebox Boom and HTTP/disconnected pseudo-players are reported as unsupported and left untouched)

## Installation

### Option 1: LMS Third-Party Plugin Repository (Recommended once a release tag is published)

1. Publish a release tag (`git tag v1.0.0 && git push origin v1.0.0`) so GitHub Actions builds and attaches `SqueezeBalance-1.0.0.zip`, then update `<sha>` in `repo.xml` with the release SHA-1.
2. In LMS, open **Settings → Manage Plugins → Additional Repositories**.
3. Add:
   ```text
   https://raw.githubusercontent.com/mattkoopmans/Squeeze-Balance/main/repo.xml
   ```
4. Apply, enable **Squeeze-Balance**, and restart LMS.

### Option 2: Manual Installation

Copy (or symlink) the `SqueezeBalance/` directory into your LMS `Plugins/` directory (check **Settings → Information** in LMS for your exact plugins folder path):

```bash
cp -r SqueezeBalance /path/to/lms/Plugins/
```

Restart Lyrion Music Server and enable **Squeeze-Balance** under **Settings → Manage Plugins**.

## Configuration

- **Server defaults:** **Settings → Advanced → Squeeze-Balance** (default enabled state, attenuation curve, max attenuation in dB, and Material Skin / Jive slider step size).
- **Per-player settings (Web UI):** **Settings → Player → Squeeze-Balance** (also accessible in Material Skin via **Player Settings → Extra Settings → Squeeze-Balance**).
- **Material Skin / Jive quick menu:** Open **Player Settings → Squeeze-Balance** (long-press in Material Skin to pin to the main view).

## CLI & JSON-RPC API

All commands target a specific player (`<player_id>` is the player MAC address or index).

| Command | Description |
| --- | --- |
| `squeezebalance balance <value>` | Set balance (`-100..100`, `+20`, `-20`, `+=5`, `-=5`, `left:5`, `right:5`, `center`, `reset`) |
| `squeezebalance balance ?` | Query current balance (`_balance`) |
| `mixer balance <value\|?>` | Standard LMS `mixer` namespace alias for `squeezebalance balance` |
| `squeezebalance slider valtag:<value>` | Slider endpoint used by Material Skin / Jive (also accepts `value:`, `balance:`, or positional value) |
| `squeezebalance nudge <delta>` | Shift balance relatively by integer `<delta>` (clamped to `-100..100`) |
| `squeezebalance reset` | Reset balance to `0` and clear channel mute |
| `squeezebalance curve <logarithmic\|constant_power\|linear\|?>` | Get or set attenuation curve |
| `squeezebalance mutechannel <none\|left\|right\|?>` | Get or set single-channel mute test mode |
| `squeezebalance status` | Return full JSON status (`supported`, `enabled`, `balance`, `curve`, `max_db`, `mute_channel`, `left_gain`, `right_gain`, `left_db`, `right_db`, `label`, `active`, etc.) |
| `squeezebalance menu [<index> <quantity>]` | Return Jive / Material Skin menu items |

### JSON-RPC Examples

Set balance to **Left 25**:

```bash
curl -s http://localhost:9000/jsonrpc.js \
  -H 'Content-Type: application/json' \
  -d '{"id":1,"method":"slim.request","params":["aa:bb:cc:dd:ee:ff",["squeezebalance","balance","-25"]]}'
```

Query full status:

```bash
curl -s http://localhost:9000/jsonrpc.js \
  -H 'Content-Type: application/json' \
  -d '{"id":1,"method":"slim.request","params":["aa:bb:cc:dd:ee:ff",["squeezebalance","status"]]}'
```

Relative nudge right by 5:

```bash
curl -s http://localhost:9000/jsonrpc.js \
  -H 'Content-Type: application/json' \
  -d '{"id":1,"method":"slim.request","params":["aa:bb:cc:dd:ee:ff",["squeezebalance","nudge","5"]]}'
```

### Home Assistant `rest_command` Example

```yaml
rest_command:
  lms_balance:
    url: "http://YOUR_LMS_HOST:9000/jsonrpc.js"
    method: POST
    content_type: "application/json"
    payload: >
      {"id":1,"method":"slim.request","params":["{{ player_id }}",["mixer","balance","{{ balance }}"]]}
```

## Development & Testing

`Plugins::SqueezeBalance::Balance` has zero LMS or CPAN dependencies and the test suite uses mocked LMS classes in pure Perl (`Test::More`).

```bash
perl -I SqueezeBalance -c SqueezeBalance/Balance.pm
prove -lv t/
bash scripts/package.sh
unzip -l dist/SqueezeBalance-*.zip
```

Pass `--update-repo-xml` to `scripts/package.sh` after creating a release archive to automatically update `version`, `url`, and `sha` in `repo.xml`.

## License

Licensed under the **GNU General Public License v2.0** (matching Lyrion Music Server). See [LICENSE](LICENSE).
