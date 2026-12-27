# Security

This page is for readers who run docker-smtp-relay on a shared or internet-facing host. It covers network exposure, the checks run before Postfix starts, the provider login, privileges and what the image contains.

## Network exposure

The example compose file publishes `0.0.0.0:25:25`, which opens the SMTP listener on every IPv4 address of the host. `ACCEPTED_NETWORKS` only decides who may send mail through the relay. Anyone who reaches the port can still connect, so internet scanners can reach Postfix's SMTP parser.

On a host with an internet-facing interface, publish the port on a LAN address only, for example `ports: ["192.0.2.10:25:25"]`, or block TCP port 25 before it reaches the host, in your router or your provider's firewall, or both. ufw and firewalld on the host do not stop it, because [Docker's ports go around ufw](https://docs.docker.com/engine/network/packet-filtering-firewalls/#docker-and-ufw) and [Docker lets its networks through firewalld](https://docs.docker.com/engine/network/packet-filtering-firewalls/#integration-with-firewalld).

The metrics port, when `METRICS_PORT` is set, has no login and shows queue sizes and ages, not message content or addresses. Publish it on a LAN address only, such as `"192.0.2.10:9154:9154"`, where your Prometheus reaches it.

Senders never log in to the relay. It accepts mail only by the sender's network address, so every host inside `ACCEPTED_NETWORKS` can send through your provider account. The list protects you only while Docker shows the relay each sender's own address. Rootless Docker and Docker Desktop do not by default. When `ACCEPTED_NETWORKS` holds the address it shows instead, everyone who reaches the port can send mail. With rootless Docker, first make it pass the real addresses on, as [Docker's page on rootless mode](https://docs.docker.com/engine/security/rootless/troubleshoot/#docker-run--p-does-not-propagate-source-ip-addresses) shows, or let only your own devices reach the port. With Docker Desktop, let only your own devices reach the port.

## Devices with only IPv6

Do not shorten the port to `"25:25"`. Docker then opens it over IPv6 too. Docker creates its networks without IPv6 by default, and there the relay sees every IPv6 caller under the network's gateway address, such as `172.18.0.1`. The default of `ACCEPTED_NETWORKS` contains that address, and so does every list that names the relay's own Docker network. Anyone who reaches the port over IPv6 can then send mail through your provider account.

Devices that also have IPv4 need nothing more, as long as they call your host by its IPv4 address. For devices with only IPv6, turn on IPv6 for the relay's Docker network first, then open the port over IPv6, and allow your devices last. Docker then shows the relay each caller's own address. This needs Docker Engine 27 or later, which gives the network an IPv6 range by itself. Leave Docker's `ip6tables` setting on, as it is by default, because without it Docker hides the callers again.

1. Look at the lines under `ports` in `compose.yaml`. Each must begin with an IPv4 address, such as `"0.0.0.0:25:25"`. Change `"25:25"` first, and remove a line with `[::]`. If `ACCEPTED_NETWORKS` already names an IPv6 range, take it out until step 6, but keep the setting, because without it the relay trusts every private IPv4 network. If no range is left, write `127.0.0.1/32`. Then add the network at the end of the file. If the file already has a `networks:` part, add only the lines below `networks:` to it.

   ```yaml
   networks:
     default:
       enable_ipv6: true
   ```

2. Run `docker compose down`, then `docker compose up -d`. With `up` alone, an older Compose keeps the old network.
3. Run `docker exec smtp-relay ip -6 addr show scope global`. It must print a line with `inet6`. If it prints nothing, the network has no IPv6, so stop here.
4. If the range of your devices or the address you will use is a public one, which means it starts with 2 or 3, first block port 25 from the internet in your router or your provider's firewall. Then add a line below the first one under `ports` with an IPv6 address of your host that these devices can reach, such as `- "[fd12:3456:789a::10]:25:25"`, and run `docker compose up -d` again. Use an address that does not change. While the host lacks it, the relay does not start, for IPv4 devices either. Do not use `[::]`, because it opens the port on every IPv6 address of the host, the public ones too.
5. Before anything else, let one of these devices send a message to that address, then run `docker logs smtp-relay`. The relay must refuse the message with `Access denied`, because the range is not allowed yet, and the `connect from` line must show the device's own address. Ignore lines with `127.0.0.1`, which are the relay's own health check. If the relay takes the message, shows another address or shows no new line, remove the line you added in step 4 and run `docker compose up -d`.
6. Add the range of your devices, and nothing wider, to `ACCEPTED_NETWORKS`, such as `"192.168.0.0/16 fd12:3456:789a::/64"`, run `docker compose up -d` and send again. The relay now takes the message. Every device in the range can then send through your provider account. In a network you share with others, list single devices with `/128`, by an address that does not change. Do not use `fd00::/8`, because Docker's own networks lie in it.

Keep the `networks` part for as long as the IPv6 line stands under `ports`. Without it Docker hides the callers again, and a stranger who reaches the port could send mail.

## Checks before Postfix starts

The relay checks every setting before it writes the Postfix configuration, and a failed check stops the start with exit code 2:

- A newline inside a setting is refused. One trailing newline, as an env file or a shell substitution often adds, is ignored by this check.
- Ports, sizes and timeouts must be whole numbers inside their range, and an over-long number is refused before the range check.
- Host names, file paths and `CONF_DIR` refuse shell metacharacters.
- `RELAY_HOST` refuses nested brackets and an opening bracket without a matching close. Any other stray bracket and a `host:port` value draw a warning, because the port belongs in `RELAY_PORT`.
- `ACCEPTED_NETWORKS` refuses `0.0.0.0/0`, `::/0`, entries without a prefix and prefixes wider than /8, so one mistyped entry cannot name the whole internet. An IPv4 entry with a leading-zero octet and an IPv6 entry with a second `/` are refused, because Postfix would never match them. An entry outside private address space draws a warning, because a mistyped prefix such as `192.168.0.0/8` passes the /8 floor and covers about 16 million public addresses.
- `SMTP_TLS_SECURITY_LEVEL` must be one of the listed levels, and the fingerprint, inbound TLS and port 465 settings must fit the level, as [Configuration](configuration.md) describes.
- `RELAY_LOGIN` and `RELAY_PASSWORD` must be set together or not at all. The login must not contain a colon, start with whitespace or end with a newline, and the password must not end with whitespace. Postfix stores the pair as `<relayhost> <login>:<password>` and trims or splits at those positions, so each of them would send a login that differs from the one you set. Every position the store keeps is accepted, so a Gmail App Password works with its spaces exactly as issued.

Recipient entries are escaped before they become Postfix patterns, and the recipient filter runs its own checks, described in [Recipient filtering](configuration.md#recipient-filtering).

## Your provider login

With a login set, the relay writes it to a file under a umask of 077, turns it into the Postfix lookup table that only root can read, and deletes the plaintext file. A trap removes the plaintext file too when a step fails or the container is stopped during that step. The relay then removes the login and password from its own environment before Postfix starts.

The values stay in the container's configuration, so anyone who can run `docker inspect` on the host can read them. The relay reads settings from environment variables only, with no file-based secret form. Keep the password in an `.env` file that only you can read, as [Secrets in files](https://github.com/cplieger/docs/blob/main/docs/hardening.md#secrets-in-files) shows.

## TLS

When the relay uses TLS to your provider, it uses TLS 1.2 or later with the `high` cipher grade. The default level, `secure`, checks the certificate chain and the host name. With a login set, the levels `none` and `may` are refused, and `encrypt` and `dane` draw a warning, because they do not prove who answers. Inbound STARTTLS on port 25 is off until you set `SMTPD_TLS_CERT_FILE` and `SMTPD_TLS_KEY_FILE`, and it uses the same protocol and cipher floor. Without them, port 25 speaks cleartext.

## Privileges and the hardened compose settings

The container runs as root, because Postfix's master process needs root to listen on port 25. Postfix runs its workers as the unprivileged `postfix` user. Add this to the service, as [No new privileges](https://github.com/cplieger/docs/blob/main/docs/hardening.md#no-new-privileges) explains:

```yaml
    security_opt:
      - "no-new-privileges:true"
```

This option stops `postqueue` from gaining the `postdrop` group through its setgid bit, and `METRICS_PORT` needs that group to read the queue. With `METRICS_PORT` set, the relay therefore starts its queue reader as the unprivileged `smtp-metrics` user with `postdrop` as an extra group. A group a process holds from its start survives no-new-privileges, so this works on any spool filesystem. The reader opens no port. The page on `METRICS_PORT` runs as `smtp-metrics` without `postdrop`, because that group can also put mail straight into the queue, past the checks port 25 applies. The page only reads the summary the reader writes.

## Accepted scanner findings

Each of these is deliberate:

- hadolint `DL3018`, unpinned apk packages. The packages come from the Alpine release of the digest-pinned base, and version pins on top of them break on base image updates.
- hadolint `DL3002` and Trivy `AVD-DS-0002`, the image runs as root. Root is needed to listen on port 25, as described above, and the Trivy finding is suppressed with its reason in `.trivyignore`.
- semgrep `ifs-tampering`, 7 findings. They flag a deliberate save-and-restore of `IFS` in the entrypoint.

Live scan results are on the repository's Security tab.

## What the image contains

The image is built on Alpine Linux, pinned by SHA digest. Postfix is built from the upstream release tarball, pinned by version and SHA-256, and the build checks the tarball's release signature with `gpgv` against the Postfix signing key committed in this repository. The build has the same features as Alpine's `postfix` package: TLS, Cyrus SASL client login, PCRE2, LMDB as the default map type and SMTPUTF8. The Cyrus SASL runtime packages and shared libraries are installed unpinned from the base image's Alpine release repository.

The image embeds a CycloneDX component for the source-built Postfix. Release SBOMs carry its name, its version, the mirror URL the build fetches from and the SHA-256 it checks.

| Component | Source |
| --- | --- |
| alpine | [Alpine](https://hub.docker.com/_/alpine) |
| postfix | [GitHub](https://github.com/vdukhovni/postfix) |
| cyrus-sasl, cyrus-sasl-login | [Alpine](https://pkgs.alpinelinux.org/packages?name=cyrus-sasl) |

[Renovate](https://github.com/renovatebot/renovate) updates every pinned dependency automatically. Image builds also run `apk upgrade`, so a package fix reaches the next build even before the base image changes.
