# Network setup: watch → Mac over HTTPS

The watch only connects over HTTPS. It uses normal trust evaluation, with no exceptions and no disabled checks. The certificate must be trusted by watchOS and must match the hostname the watch connects to. Without TLS, the service refuses to listen anywhere but loopback.

## Recommended: Tailscale Funnel (home, iPhone hotspot, anywhere)

Neil chose this on 14 December 2026. One setup covers home Wi-Fi and the iPhone hotspot.

**How it works.** The Shell service listens only on the Mac itself (`127.0.0.1:8443`). Tailscale Funnel gives the Mac a public address, `https://<mac>.<tailnet>.ts.net`, with a publicly trusted certificate. Requests to that address reach the service through an outbound connection the Mac opens, so no router ports are opened. The watch can't run Tailscale, which is why this uses Funnel (public) rather than Serve (tailnet only).

**What protects it.** The address can be found on the internet, so treat every request as coming from a stranger:
- Every endpoint except health and pairing needs a device token (256 random bits, stored hashed).
- Pairing only works with a code from `pair` on the Mac. Codes last 5 minutes, work once and burn after 5 wrong tries. More than 20 failures in 10 minutes blocks all pairing for a while.
- Uploads are capped at 8 MiB and 90 seconds.
- `[llm] daily_call_limit` (default 100) caps Claude calls in any 24 hours, so a leaked token can't run up a bill. Over the cap, the watch shows "The Mac's daily Claude limit is reached" with Retry. Nothing is sent to Claude.
- The Claude key and the Dojo files never leave the Mac. Logs hold IDs, timings and error codes only.
- If the watch is lost: in `shell/service`, run `.venv/bin/python -m shell_service devices`, then `... revoke <device-id>`. To close the door entirely: `tailscale funnel reset`.

**Setup (about 30 minutes, once).** The commands below were checked against Tailscale's CLI source code, not run on a Mac. Report any difference.

1. Install Tailscale on the Mac and sign in. This is your account; Shell never touches it. Make sure the `tailscale` command works in Terminal. If it isn't found, the Tailscale app's settings offer to install the command-line tool.
2. Find the Mac's name: `tailscale status` (first line), or the admin console's Machines page. The address is `https://<that name>.<your tailnet>.ts.net`.
3. In `~/ShellService/config.toml` (see `service/config.example.toml`):
   ```toml
   [service]
   host = "127.0.0.1"
   port = 8443
   hostname = "<mac>.<tailnet>.ts.net"
   public_url = "https://<mac>.<tailnet>.ts.net"
   ```
   Leave `[tls]` out. Tailscale handles the certificate.
4. Start Shell: `shell/scripts/run-service.sh`. It should print `Watch address: https://...`.
5. In a second Terminal window, turn on Funnel in the background:
   ```bash
   tailscale funnel --bg 8443
   ```
   This forwards public port 443 to `http://127.0.0.1:8443`. If Tailscale says HTTPS or Funnel isn't enabled for your tailnet, it prints a link; open it, approve, and run the command again. The first request can take a minute while the certificate is issued.
   Check it with `tailscale funnel status`. Turn it off with `tailscale funnel reset`.
6. **Test from outside your home.** On the iPhone, turn Wi-Fi off and open `https://<mac>.<tailnet>.ts.net/v1/health` in Safari. A short `{"ok":true,...}` reply means the outside path works.
7. Pair the watch: run `cd shell/service && .venv/bin/python -m shell_service pair`, then on the watch enter the Watch address (the `https://` is optional) and the code.
8. **Keep the Mac awake and online.** System Settings → Energy (or Battery → Options): prevent automatic sleeping when the display is off, and keep it on power. If the Mac sleeps or goes offline, the watch shows "Saved on watch. Mac unavailable." and keeps the clip until it can send.

**On the iPhone hotspot.** The watch reaches the address over whatever internet it has: the hotspot, the iPhone's own connection, or home Wi-Fi. Nothing on the phone needs configuring. Record the time from tapping Stop to the answer appearing, once at home and once on the hotspot, and add both to the status table.

## Without Tailscale: home Wi-Fi only

Use this only if Funnel isn't wanted. The watch then works on home Wi-Fi only.


The setup below is recommended because it needs nothing installed on the watch.

1. **A hostname you control.** For example `shell.<your-domain>`. A subdomain of a domain you already own is fine.
2. **A publicly trusted certificate for it.** Use Let's Encrypt with a DNS-01 challenge, so the Mac never has to be reachable from the internet:
   `brew install certbot` plus the DNS plugin for your provider, then
   `certbot certonly --dns-<provider> -d shell.<your-domain>`.
   Point `[tls] certfile` at `fullchain.pem` and `keyfile` at `privkey.pem`. Renewal runs every 60 to 90 days.
3. **Make the watch resolve the hostname to the Mac's LAN address.** Either:
   - add a local DNS override on the router (`shell.<your-domain>` → the Mac's LAN IP), or
   - publish an A record pointing at the LAN IP. This works, but it puts a private address in public DNS.

   Give the Mac a DHCP reservation so the address doesn't move.
4. **Config:** `host = "0.0.0.0"`, `port = 8443`, `hostname = "shell.<your-domain>"`, the `[tls]` section filled in, and no `public_url`.
5. **Firewall:** allow incoming connections for the Python binary in System Settings → Network → Firewall.
6. **Keep the Mac awake while testing.** Use `caffeinate -dimsu` in a terminal, or Energy settings. When the Mac sleeps, the watch shows "Saved on watch. Mac unavailable." and keeps the clip.
7. **Verify from another device on the Wi-Fi first:**
   `curl https://shell.<your-domain>:8443/v1/health` must succeed **without** `-k`.
   Then pair the watch. The watch reaching `/v1/pair` is the real test.

A paired iPhone may carry the watch's traffic, which is normal. Nothing on the phone has to be touched.

### Not recommended

- **A self-signed certificate or private CA on the watch.** Installing a configuration profile with a root CA through the Watch app on iPhone can work, but it is fragile and needs the phone. Use a publicly trusted certificate.
- **Plain HTTP or ATS exceptions.** The app ships with no `NSAppTransportSecurity` exceptions. Keep it that way.

## Simulator

Simulator `localhost` checks the UI flow only. It never proves the Ultra can reach the Mac.

```bash
brew install mkcert
mkcert -install
mkcert -cert-file ~/ShellService/tls/localhost.pem -key-file ~/ShellService/tls/localhost-key.pem localhost 127.0.0.1
# Trust mkcert's root in the booted watch simulator:
xcrun simctl keychain booted add-root-cert "$(mkcert -CAROOT)/rootCA.pem"
```

Use a second config with `host = "127.0.0.1"`, `hostname = "localhost"` and those two files under `[tls]`. Pair the simulator with `https://localhost:8443`.

Not verified: `simctl keychain` is documented for iOS simulators. If it doesn't take on the watchOS simulator, install the root by dragging `rootCA.pem` onto the simulator and enabling it under Settings → General → About → Certificate Trust Settings. If that isn't offered either, use the home Wi-Fi setup above with the real hostname from the simulator.
