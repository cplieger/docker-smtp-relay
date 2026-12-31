# Security

This page is for readers who run docker-smtp-relay on a shared or internet-facing host. It covers network exposure, the checks run before Postfix starts, the provider login, privileges and what the image contains.

## Network exposure

The example compose file publishes `25:25`, which opens the SMTP listener on every IPv4 and IPv6 address of the host. `ACCEPTED_NETWORKS` only decides who may send mail through the relay. Anyone who reaches the port can still connect, so internet scanners can reach Postfix's SMTP parser.

On a host with an internet-facing interface, publish the port on LAN addresses only, for example `ports: ["192.0.2.10:25:25", "[fd12:3456:789a::10]:25:25"]`, or block TCP port 25 before it reaches the host, in your router or your provider's firewall, or both. ufw and firewalld on the host do not stop it, because [Docker's ports go around ufw](https://docs.docker.com/engine/network/packet-filtering-firewalls/#docker-and-ufw) and [Docker lets its networks through firewalld](https://docs.docker.com/engine/network/packet-filtering-firewalls/#integration-with-firewalld).

The metrics port, when `METRICS_PORT` is set, has no login and shows queue sizes and ages, not message content or addresses. Publish it on a LAN address only, such as `"192.0.2.10:9154:9154"`, where your Prometheus reaches it.

Senders never log in to the relay. It accepts mail only by the sender's network address, so every host inside `ACCEPTED_NETWORKS` can send through your provider account. The list protects you only while Docker shows the relay each sender's own address. Rootless Docker and Docker Desktop do not by default. When `ACCEPTED_NETWORKS` holds the address it shows instead, everyone who reaches the port can send mail. With rootless Docker, first make it pass the real addresses on, as [Docker's page on rootless mode](https://docs.docker.com/engine/security/rootless/troubleshoot/#docker-run--p-does-not-propagate-source-ip-addresses) shows, or let only your own devices reach the port. With Docker Desktop, let only your own devices reach the port.

## IPv6

Your devices can send over IPv4 and over IPv6. The relay decides by the address it sees, so Docker has to show it each caller's own address. For IPv6 it does that only when the relay's Docker network has IPv6, which Docker does not turn on by itself. On a network without it, the relay sees every IPv6 caller under the network's gateway address, such as `172.18.0.1`. The default of `ACCEPTED_NETWORKS` contains that address, and so does every list that names the relay's own Docker network. Anyone who reaches the port over IPv6 could then send mail through your provider account.

So the example gives the relay a network of its own that has IPv6, and these parts belong together:

```yaml
    networks:
      - mail

    ports:
      - "25:25"

networks:
  mail:
    enable_ipv6: true
```

- When you copy the service into another compose file, copy the network too. Without it Docker Compose reports an undefined network and starts nothing.
- `enable_ipv6` needs Docker Engine 27 or later, which gives the network an IPv6 range by itself, and a host whose `ip6tables` works. Otherwise Docker refuses to make the network, and the relay does not start. Then remove the line `enable_ipv6: true` and write the port as `"0.0.0.0:25:25"`, which opens it over IPv4 alone. Do the same with rootless Docker and Docker Desktop, which can hide callers all the same.
- Leave Docker's `ip6tables` setting on, as it is by default. Without it Docker hides the callers again.
- List the IPv6 range of your own devices in `ACCEPTED_NETWORKS` and nothing wider, such as `fd12:3456:789a::/64`. Do not use `fd00::/8`, because Docker's own networks lie in it. A device can call from a local address, which starts with `fd`, or from a public one, which starts with 2 or 3. Many providers change the public range from time to time, so prefer the local one and let your devices call the host by its local address.
- A device that calls over IPv6 and whose range is missing gets `Access denied`, also when its IPv4 address is in the list. The `NOQUEUE: reject` line in the log shows the address it called from.
- **Add an address only when the device itself shows it** in its network settings. Any other address in the log, such as `172.18.0.1` or one that starts with `fd` and ends with `::1`, belongs to Docker or to a router on the way, which then hides the callers. Whoever adds that one lets every stranger send who arrives under it. Write `"0.0.0.0:25:25"` instead and run `docker compose up -d`.
- In a network you share with others, list single devices with `/128`, by an address that does not change.

### Adding IPv6 to a relay you already run

Do these steps in this order, and allow your devices last.

1. Add the network above to your `compose.yaml` and to the relay's service. When other apps in the same file send through the relay by its name, turn on IPv6 for the network they share instead: put `default:` with `enable_ipv6: true` under `networks:`, leave the services as they are, and run `docker compose down` first. Keep the port as it is, with an IPv4 address in front. If `ACCEPTED_NETWORKS` already names an IPv6 range, take it out until step 5. Run `docker compose up -d`.
2. Run `docker exec smtp-relay ip -6 addr show scope global`. It must print a line with `inet6`. If it prints nothing, the network has no IPv6, so stop here.
3. Leave the line under `ports` as it is, so nothing changes over IPv4. Add `- "[::]:25:25"` below it, or an IPv6 address of your host in place of `::`, such as `- "[fd12:3456:789a::10]:25:25"`. Run `docker compose up -d`.
4. Send a message from a device over IPv6, then run `docker logs smtp-relay`. The relay must refuse it with `Access denied`, because the range is not in the list yet, and the `connect from` line must show the device's own address. Ignore lines with `127.0.0.1`, which are the relay's own health check. If the relay takes the message or shows any address that is not the device's own, something hides the callers. Take the line of step 3 out again, run `docker compose up -d` and stop here.
5. Add the range of that address to `ACCEPTED_NETWORKS`, such as `fd12:3456:789a::/64`, run `docker compose up -d` and send again. The relay now takes the message.

## Checks before Postfix starts

The relay checks every setting before Postfix starts, and a failed check stops the start with exit code 2:

- A newline inside a setting is refused. One trailing newline, as an env file or a shell substitution often adds, is ignored by this check.
- Ports, sizes and timeouts must be whole numbers inside their range, and an over-long number is refused before the range check.
- Host names, file paths and `CONF_DIR` refuse shell metacharacters.
- `RELAY_HOST` refuses brackets that do not fit and a `host:port` value, because the port belongs in `RELAY_PORT`.
- `ACCEPTED_NETWORKS` takes only addresses and networks, and refuses `0.0.0.0/0`, `::/0` and prefixes wider than /8, so one mistyped entry cannot name the whole internet. Postfix then reads the list, and the start stops with its words when it cannot use an entry, such as `192.168.1.5/24`, which should be `192.168.1.0/24`. An entry outside private address space draws a warning, because a mistyped prefix such as `192.0.0.0/8` passes the /8 floor and covers about 16 million public addresses.
- `SMTP_TLS_SECURITY_LEVEL` must be one of the listed levels, and the fingerprint, inbound TLS and port 465 settings must fit the level, as [Configuration](configuration.md) describes.
- `RELAY_LOGIN` and `RELAY_PASSWORD` must be set together or not at all. The login must not contain a colon, start with whitespace or end with a newline, and the password must not end with whitespace. Postfix stores the pair as `<relayhost> <login>:<password>` and trims or splits at those positions, so each of them would send a login that differs from the one you set. Every position the store keeps is accepted, so a Gmail App Password works with its spaces exactly as issued.

Recipient entries are escaped before they become Postfix patterns, and the recipient filter runs its own checks, described in [Recipient filtering](configuration.md#recipient-filtering).

## Your provider login

With a login set, the relay writes it to a file under a umask of 077, turns it into the Postfix lookup table that only root can read, and deletes the plaintext file. A trap removes the plaintext file too when a step fails or the container is stopped during that step. The relay then removes the login and password from its own environment before Postfix starts.

A password in `RELAY_PASSWORD` stays in the container's configuration, so anyone who can run `docker inspect` on the host can read it. Set `RELAY_PASSWORD_FILE` to read it from a file instead, as [Secrets in files](https://github.com/cplieger/docs/blob/main/docs/hardening.md#secrets-in-files) shows. The relay warns when everyone can read that file.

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
- semgrep `ifs-tampering`. The findings flag a deliberate save-and-restore of `IFS` in the entrypoint.

Live scan results are on the repository's Security tab.

## What the image contains

The image is built on Alpine Linux, pinned by SHA digest, and takes Postfix, the Cyrus SASL login modules and everything they need from Alpine's packages. They are brought up to date at each build, and the image is built again at least once a week, so a repair of Postfix arrives within about a week after Alpine has published it. `docker exec smtp-relay postconf mail_version` shows the version.

| Component | Source |
| --- | --- |
| alpine | [Alpine](https://hub.docker.com/_/alpine) |
| postfix | [Alpine](https://pkgs.alpinelinux.org/packages?name=postfix), from its [source](https://github.com/vdukhovni/postfix) |
| cyrus-sasl, cyrus-sasl-login | [Alpine](https://pkgs.alpinelinux.org/packages?name=cyrus-sasl) |

[Renovate](https://github.com/renovatebot/renovate) updates the pinned base image.
