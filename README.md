# Server maintenance

Keeps an Ubuntu LTS server up to date **without** upgrading it to a new Ubuntu release.
Everything runs on the server itself, after you log in with SSH.

## The one command

SSH into the server, then run:

```bash
curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash
```

Use the same command on a new server and every time after. It:

1. Installs git if it is missing.
2. Downloads this repository to `~/server-maintenance`, or updates it if it is already there.
3. If Ubuntu Pro is not attached yet, asks for your token once. Typing is hidden, and you can press
   Enter to skip. Servers that are already attached are not asked.
4. Runs `maintain.sh` with sudo (it asks for your sudo password).

To only see what would change, add `-s -- --check`. To also reboot when an update needs it, add
`-s -- --reboot`:

```bash
curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash -s -- --check
```

```bash
curl -fsSL https://raw.githubusercontent.com/sreekanthvp7/server-maintenance/main/setup.sh | bash -s -- --reboot
```

Once a server has been set up, this shorter command does the same maintenance:

```bash
cd ~/server-maintenance && git pull && sudo ./maintain.sh
```

## What maintain.sh does

Every step is safe to run again and again. A step that is already done is skipped.

1. **Turns off the "New release ... available" prompt** (`Prompt=never`), so the server stays on its
   current LTS release.
2. **Moves stray `*.bak-*` files** out of `/etc/apt/sources.list.d` to `/root/apt-sources-backup/`.
   This stops the `N: Ignoring file ...` notice.
3. **Attaches Ubuntu Pro** if it is not attached and a token was given. See [Ubuntu Pro](#ubuntu-pro).
4. **Installs all package updates** (`apt-get upgrade`, including new kernels and ESM updates).
   Your existing config files are kept, and packages that are no longer needed (old kernels) are removed.
5. **Turns off fwupd's Secure Boot list updates (KEK, db, dbx), only if Secure Boot is disabled.**
   The Lenovo ThinkCentre M710q BIOS rejects these updates, and they do nothing with Secure Boot off.
   It also **reports real firmware updates** (BIOS, SSD) but never installs firmware. Do that yourself
   with `sudo fwupdmgr update`, when you can reach the machine.
6. **Says whether a reboot is needed.** It only reboots if you add `--reboot`.

Everything it prints is also saved to `/var/log/server-maintenance.log` (readable by root only).

| Command | What it does |
|---|---|
| `sudo ./maintain.sh --check` | Report only: shows what is pending and changes nothing |
| `sudo ./maintain.sh` | Apply everything |
| `sudo ./maintain.sh --reboot` | Apply everything, then reboot in 1 minute if an update needs it |
| `sudo ./maintain.sh --no-autoremove` | Apply, but keep packages that are no longer needed |
| `sudo ./maintain.sh --pro-token-file FILE` | Also attach Ubuntu Pro with the token in FILE, if not attached |

## Ubuntu Pro

The token is **never** stored in this repository: the repository is public, and anyone with the
token could attach their machines to your subscription. Find your token at ubuntu.com/pro/dashboard.

- **With the one command:** paste the token when it asks. It is kept in a temporary file for that
  run only, then deleted.
- **By hand:** run `sudo pro attach`. It shows a code to enter at ubuntu.com/pro/attach.
- **Scheduled runs:** to let `maintain.sh` attach without asking, keep the token on the server in
  `/etc/server-maintenance/pro-token`, readable by root only:

```bash
sudo install -d -m 700 /etc/server-maintenance
```

```bash
sudo nano /etc/server-maintenance/pro-token
```

```bash
sudo chmod 600 /etc/server-maintenance/pro-token
```

`maintain.sh` passes the token to `pro attach` through a temporary file that only root can read,
then deletes that file. The token is never written to the log or put on a command line.

The free subscription covers up to 5 machines.

## Good to know

- **This repository is public.** Anyone can read it, so never commit passwords, tokens or your
  server addresses.
- **Docker, Webmin and other added repositories are upgraded too.** A Docker upgrade restarts the
  Docker service, so containers restart. To control Docker upgrades yourself:
  `sudo apt-mark hold docker-ce docker-ce-cli containerd.io` (undo with `apt-mark unhold`).
- **"Held back" packages** are normal. Ubuntu rolls some updates out in stages ("phased updates"),
  and they install in a later run.
- **Secure Boot:** if you turn Secure Boot on later, turn fwupd's Secure Boot updates back on with
  `sudo fwupdmgr reset-config fwupd`. The script leaves them alone while Secure Boot is on.
- **BIOS:** Lenovo does not offer the M710q BIOS through fwupd. Download it from Lenovo's support
  site and install it while you are at the machine.

## Optional: run it on a schedule with Webmin

In Webmin, open **System → Scheduled Cron Jobs → Create a new scheduled cron job**:

- **Execute cron job as:** `root`
- **Command:** `/home/ubuntu/server-maintenance/maintain.sh`
- **When to execute:** for example weekly, at a quiet time

This runs the copy that is already on the server. Run `git pull` yourself when you change the script.
