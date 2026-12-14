# Network setup: watch → Mac over HTTPS

The watch only connects over HTTPS. It uses normal trust evaluation, with no exceptions and no disabled checks. The certificate must be trusted by watchOS and must match the hostname the watch connects to. Without TLS, the service refuses to listen anywhere but loopback.

## Home Wi-Fi (milestones 1 and 2)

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
4. **Config:** `host = "0.0.0.0"`, `port = 8443`, `hostname = "shell.<your-domain>"`.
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

## Away from home (milestone 3, needs approval)

Don't open the service to the internet until Neil approves a remote endpoint. Options to evaluate then: a reverse proxy on a small host with mutual authentication, or a tunnel provider that terminates TLS for your hostname. Device tokens and pairing stay as they are.
