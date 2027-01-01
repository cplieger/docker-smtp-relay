# docker-smtp-relay

[![Image Size](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/cplieger/docker-smtp-relay/badges/size.json)](https://github.com/cplieger/docker-smtp-relay/pkgs/container/docker-smtp-relay) [![Platforms](https://img.shields.io/badge/platforms-amd64%20%7C%20arm64-blue)](https://github.com/cplieger/docker-smtp-relay/pkgs/container/docker-smtp-relay) [![base: Alpine](https://img.shields.io/badge/base-Alpine-0D597F?logo=alpinelinux)](https://github.com/cplieger/docker-smtp-relay/blob/main/Dockerfile) [![SBOM](https://img.shields.io/badge/SBOM-SPDX-1D4ED8)](https://github.com/cplieger/docker-smtp-relay/releases)

This README may describe changes that are not released yet. For the newest stable release, follow the [README on the `main` branch](https://github.com/cplieger/docker-smtp-relay/blob/main/README.md).

<!-- hub-overview BEGIN -->
docker-smtp-relay gives the apps and devices on your network one place to send email, and forwards it through your provider, such as AWS SES, Gmail or Mailgun. It only sends mail and holds no mailboxes.

## What it does

docker-smtp-relay lets every app on your network send email through one provider account:

- Your apps send to port 25 on your Docker host, with no login to set up in each app.
- Your provider login lives in one container, and by default mail leaves over TLS with certificate checks.
- Mail is queued and retried while your provider is unreachable.
- It checks each setting's format before it starts and names a wrong one in the log.
- It can limit which addresses your apps may send to.

## Who it is for

docker-smtp-relay is built for a home lab where a NAS, Grafana, Paperless-ngx, Uptime Kuma or IoT devices send alerts by email. Devices that cannot log in or use TLS can still send through the relay.

You need an email provider account that accepts SMTP, with its server name, port and login. For Gmail, the login is an App Password. Keep port 25 off the internet.

Other projects suit other needs:

- Consider [docker-mailserver](https://docker-mailserver.github.io/docker-mailserver/latest/) if you want your own mailboxes. It is a full mail server with SMTP, IMAP, anti-spam and anti-virus.
- Consider [Apprise](https://github.com/caronc/apprise) if you want alerts in Telegram, Discord, Slack or Gotify. It sends to most popular notification services with one syntax.

docker-smtp-relay is free software under the Apache-2.0 license.
<!-- hub-overview END -->

## Quick start

The image is on GitHub Container Registry and on Docker Hub as `cplieger/docker-smtp-relay`, for `amd64` and `arm64`. This is the [`compose.yaml`](compose.yaml) in this repository.

```yaml
services:
  smtp-relay:
    image: ghcr.io/cplieger/docker-smtp-relay:v3
    container_name: smtp-relay
    restart: unless-stopped

    environment:
      RELAY_HOST: "email-smtp.us-east-1.amazonaws.com"  # your provider's SMTP server name
      RELAY_LOGIN: "${RELAY_LOGIN:?set RELAY_LOGIN in .env}"  # the SMTP username your provider gives you
      RELAY_PASSWORD: "${RELAY_PASSWORD:?set RELAY_PASSWORD in .env}"  # for Gmail, the App Password with its spaces
      RELAY_PORT: "587"  # 587 = STARTTLS, 465 = implicit TLS
      # The networks your apps send mail from, over IPv4 and IPv6. For apps in other containers, add their Docker
      # network's ranges from "docker network inspect".
      ACCEPTED_NETWORKS: "192.168.0.0/16 fd12:3456:789a::/64"

    networks:
      - mail  # described at the end of this file

    ports:
      # Needs "enable_ipv6" at the end of this file: without it Docker hides who calls over IPv6, so a stranger could
      # send mail. With Docker Desktop or a Docker older than 27, remove that line and write "0.0.0.0:25:25".
      - "25:25"

    volumes:
      # Replace /path/to/smtp-relay-spool with a folder on your host before the first start.
      - "/path/to/smtp-relay-spool:/var/spool/postfix"  # keeps queued mail across restarts

networks:
  mail:
    enable_ipv6: true  # shows the relay each caller's own IPv6 address
```

1. Replace `/path/to/smtp-relay-spool` with a folder on your host, such as `/opt/smtp-relay/spool`.
2. Set `RELAY_HOST` to your provider's SMTP server. For Gmail, use `smtp.gmail.com`.
3. Put your provider login in a file named `.env` beside `compose.yaml`. For Gmail, paste the App Password inside the quotes as Google shows it, spaces included.

   ```sh
   RELAY_LOGIN=your-relay-login
   RELAY_PASSWORD='your-relay-password'
   ```

   Run `chmod 600 .env` so only you can read it. Compose refuses to start while either value is missing.
4. Set `ACCEPTED_NETWORKS` to the networks your apps send from. Your router shows the IPv4 and the IPv6 range of your home network. Leave the IPv6 range out if you have none. For apps in other containers, add their Docker network's range, which `docker network inspect <network>` shows as `Subnet`.
5. Run `docker compose up -d`.
6. In each app's email settings, enter your Docker host's address as the SMTP server, port 25, with no login and no encryption.
7. In the same settings, set the sender address to one your provider lets your account send from. The relay passes it through unchanged.

Run `docker logs smtp-relay`. You should see `msg="starting smtp-relay"`. If you see `upstream relay unreachable at startup`, check `RELAY_HOST`, `RELAY_PORT` and your firewall. Mail queues until the relay reaches your provider.

## Configuration reference

Every setting is an environment variable, checked each time the container starts. After a change, run `docker compose up -d` to recreate the container with the new values. A setting that fails its check stops the start with exit code 2 and a `level=error` line that names it.

| Variable | Description | Default |
| --- | --- | --- |
| `RELAY_HOST` | Your provider's SMTP server, such as `email-smtp.us-east-1.amazonaws.com`, `smtp.gmail.com` or `smtp.mailgun.org` | required |
| `RELAY_LOGIN` | SMTP username, set together with `RELAY_PASSWORD`. For a server that needs no login, delete both lines from the compose file | _(unset)_ |
| `RELAY_PASSWORD` | SMTP password. Spaces inside it are kept, so a Gmail App Password works as issued. It must not end with whitespace. To read it from a secret file, set `RELAY_PASSWORD_FILE` instead | _(unset)_ |
| `RELAY_PORT` | `587` for STARTTLS, `465` for implicit TLS, which email settings often call SSL. With `465`, the relay refuses the `SMTP_TLS_SECURITY_LEVEL` values `none`, `may` and `dane` | `587` |
| `SMTP_TLS_SECURITY_LEVEL` | How the relay checks your provider's certificate. `secure` checks the chain and the host name | `secure` |
| `ACCEPTED_NETWORKS` | Space-separated IPv4 or IPv6 networks, in CIDR form, and single addresses allowed to send through the relay. The relay refuses `0.0.0.0/0`, `::/0` and any prefix shorter than /8 | `192.168.0.0/16 172.16.0.0/12 10.0.0.0/8` |
| `RECIPIENT_RESTRICTIONS` | Space-separated addresses, domains or patterns the relay may send to. Empty sends to anyone | _(unset)_ |
| `MESSAGE_SIZE_LIMIT` | Largest message accepted, in bytes, from 1 to 104857600 | `10240000` |
| `SMTP_HOSTNAME` | The name the relay gives when it connects to your provider. Use a full domain name, because some servers refuse a short one | `smtp-relay.local` |
| `SMTPD_TLS_CERT_FILE` | Certificate file in PEM form, to offer STARTTLS to your apps on port 25. Set it with `SMTPD_TLS_KEY_FILE` | _(unset)_ |
| `SMTPD_TLS_KEY_FILE` | Private key file in PEM form for that certificate | _(unset)_ |
| `STARTUP_PROBE` | `true` checks at start that your provider's server answers on its port, and logs the result | `true` |
| `METRICS_PORT` | Port, 1 to 65535 and not 25, for a Prometheus metrics page about the mail queue. Unset serves no page | _(unset)_ |

The image logs in UTC, and `TZ` has no effect. [Configuration](docs/configuration.md) lists every other setting and covers the TLS levels, inbound TLS, recipient filtering and provider examples.

| Mount | Description |
| --- | --- |
| `/var/spool/postfix` | Postfix mail queue, kept across restarts |

| Port | Description |
| --- | --- |
| `25` | SMTP, where your apps send mail |
| `METRICS_PORT`, when set | Prometheus metrics at `/metrics`, with no login. Publish it only to the network your Prometheus uses |

## Security

The example publishes port 25 on every IPv4 and IPv6 address of your host. Anyone who reaches the port can connect, but the relay takes mail only from callers whose address it sees inside `ACCEPTED_NETWORKS`, and from programs in its own container.

On a host with an internet-facing interface, publish it on LAN addresses only, such as `"192.0.2.10:25:25"`, or block port 25 in your router or your provider's firewall. Over IPv6 no address translation hides your host, so there only a firewall keeps strangers from connecting. Most home routers have one that is on. [ufw and firewalld on the host do not stop it](docs/hardening.md#network-exposure). Never remove `enable_ipv6` from the example while the port is `"25:25"`, because a stranger could then send mail [over IPv6](docs/hardening.md#ipv6). Rootless Docker and Docker Desktop can hide callers whatever you write, [over IPv4 too](docs/hardening.md#network-exposure), so there write `"0.0.0.0:25:25"` and let only your own devices reach the port. The metrics port has no login, so publish it the same way.

Your apps send to the relay without encryption unless you set `SMTPD_TLS_CERT_FILE` and `SMTPD_TLS_KEY_FILE`. With a login set, the relay refuses the TLS levels `none` and `may` for the connection to your provider.

The relay copies the provider login into a file only root can read. `docker inspect` still shows a password in `RELAY_PASSWORD`, but not one in the file that `RELAY_PASSWORD_FILE` names. The container starts as root to listen on port 25, and Postfix runs its workers as an unprivileged user. [Security](docs/hardening.md) covers hardening, every check the relay runs and what the image contains.

## Troubleshooting

Every 30 seconds, the healthcheck checks that Postfix answers on port 25 with its `220` greeting and that its queue has room for a message. Unhealthy means that Postfix is not answering, or that it refuses every message because the disk of the queue is full or cannot be written. `docker inspect smtp-relay` shows which. The check never contacts your provider, so a healthy relay can still fail to deliver mail. If Postfix stops, the container exits and Docker's restart policy starts it again. Queued mail stays on the spool volume and is retried. When the container turns unhealthy, Docker alerts no one. [Knowing the app is alive](docs/monitoring.md#knowing-the-app-is-alive) lists what can alert you.

- The container exits at start. The `level=error` line names the setting to fix.
- The log shows `upstream relay unreachable at startup`. `RELAY_HOST` or `RELAY_PORT` is wrong, or a firewall blocks the connection.
- An app reports `Access denied` when it sends. Its address is outside `ACCEPTED_NETWORKS`. The `NOQUEUE: reject` line in the log shows the address it came from, which can be an IPv6 one. Add it only when it is an address of that device. Any other address belongs to Docker or a router, which hides the device, and [IPv6](docs/hardening.md#ipv6) says what to do then.
- Delivery lines show `status=deferred`. Your provider could not be reached, or it refused the login or the TLS check. The line carries the reason, and Postfix retries the message for up to 5 days.

## Monitoring

docker-smtp-relay can serve Prometheus metrics about its mail queue when `METRICS_PORT` is set, and Postfix logs every delivery attempt. Alert rules for Prometheus and for Loki ship in [`alerts/`](alerts/). [Monitoring and alerts](docs/monitoring.md) says which to load and why alerts about the relay should not travel by email. The image has a Docker healthcheck, and [Knowing the app is alive](docs/monitoring.md#knowing-the-app-is-alive) says what it proves and who is told.

## Documentation

- [Configuration](docs/configuration.md) lists every setting, with the TLS levels, inbound TLS and recipient filtering.
- [Security](docs/hardening.md) covers network exposure, IPv6, the hardened compose settings and what the image contains.
- [Monitoring and alerts](docs/monitoring.md) explains the metrics, the log lines, both rule files and who tells you the relay stopped.
- [How docker-smtp-relay works](docs/how-it-works.md) describes the design and what happens at each start.

## Credits

docker-smtp-relay packages [Postfix](https://github.com/vdukhovni/postfix), which does all the mail handling, and all credit for it goes to its maintainers. You may take Postfix under either the Eclipse Public License 2.0 or the IBM Public License 1.0.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Disclaimer

This project is built with care and follows security best practices, but it is intended for personal / self-hosted use. No guarantees of fitness for production environments. Use at your own risk.

This project was built with AI assistance. The human maintainer defines architecture, supervises implementation, and makes all final decisions.

## License

Apache-2.0. See [LICENSE](LICENSE).

The image carries the license text of every bundled component under `/usr/share/licenses/`. The build collects the Alpine packages' license texts: each package's license files from its source archives on Alpine's distfiles mirror, plus the SPDX text of each license it declares. [`licenses/APK-MANIFEST`](licenses/APK-MANIFEST) names every Alpine package in the image, and the build fails when a package is installed but not listed, listed but not installed, or has no license text.

It contains Postfix as Alpine Linux packages it, which you may take under either the Eclipse Public License 2.0 or the IBM Public License 1.0. The license text of every package is in the image under `/usr/share/licenses/`. `APK-MANIFEST` in that folder names, for each package, the exact commit of Alpine's build recipe, and `SOURCE-CODE.txt` says where the source is. The upstream source repository is [vdukhovni/postfix](https://github.com/vdukhovni/postfix).
