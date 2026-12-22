# Server maintenance

One script, `maintain.sh`, that keeps an Ubuntu LTS server up to date **without** upgrading it
to a new Ubuntu release. Put it on every server with `git clone`, and use `git pull` to get changes.

## What it does

Every step is safe to run again and again. A step that is already done is skipped.

1. **Turns off the "New release ... available" prompt** (`Prompt=never`), so the server stays on its
   current LTS release.
2. **Installs all package updates** (`apt-get upgrade`, including new kernels). Your existing config
   files are kept, and packages that are no longer needed (old kernels) are removed.
3. **Turns off fwupd's Secure Boot list updates (KEK, db, dbx), only if Secure Boot is disabled.**
   The Lenovo ThinkCentre M710q BIOS rejects these updates, and they do nothing with Secure Boot off.
4. **Reports real firmware updates** (BIOS, SSD). It never installs firmware. Do that yourself
   with `sudo fwupdmgr update`, when you can reach the machine.
5. **Moves stray `*.bak-*` files** out of `/etc/apt/sources.list.d` to `/root/apt-sources-backup/`.
   This stops the `N: Ignoring file ...` notice.
6. **Says whether a reboot is needed.** It only reboots if you add `--reboot`.

Everything it prints is also saved to `/var/log/server-maintenance.log`.

## First time on each server

Log in as `ubuntu` and clone the repository into your home folder. It is public, so no password
or key is needed. If `git` is missing, install it first with `sudo apt install git`.

```bash
git clone https://github.com/sreekanthvp7/server-maintenance.git ~/server-maintenance
```

Then see what the script would change, without changing anything:

```bash
cd ~/server-maintenance && sudo ./maintain.sh --check
```

## Every time

On a server:

```bash
cd ~/server-maintenance && git pull && sudo ./maintain.sh
```

| Command | What it does |
|---|---|
| `sudo ./maintain.sh --check` | Report only: shows what is pending and changes nothing |
| `sudo ./maintain.sh` | Apply everything |
| `sudo ./maintain.sh --reboot` | Apply everything, then reboot in 1 minute if an update needs it |
| `sudo ./maintain.sh --no-autoremove` | Apply, but keep packages that are no longer needed |

## All servers at once, from Windows

The `windows` folder has `run-all.ps1`. It connects to each server in turn, runs `git pull` and
then `maintain.sh`.

1. Copy `windows\hosts.example.txt` to `windows\hosts.txt` and put your servers in it, one per line
   (for example `ubuntu@10.0.0.5`). `hosts.txt` is ignored by git, so your addresses stay off GitHub.
2. In PowerShell, in the `windows` folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\run-all.ps1 -Check
```

```powershell
powershell -ExecutionPolicy Bypass -File .\run-all.ps1
```

Add `-Reboot` to the second command to reboot the servers that need it. For each server you type the
SSH password, then the sudo password. At the end you get a table showing which servers succeeded.

**To stop typing the SSH password** (once per server, in PowerShell):

```powershell
ssh-keygen -t ed25519
```

```powershell
type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh ubuntu@SERVER-ADDRESS "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
```

## Good to know

- **This repository is public.** Anyone can read it, so never commit passwords, tokens or your
  server addresses. Keep the server list in `windows\hosts.txt`, which git ignores.
- **Docker, Webmin and other added repositories are upgraded too.** A Docker upgrade restarts the
  Docker service, so containers restart. To control Docker upgrades yourself:
  `sudo apt-mark hold docker-ce docker-ce-cli containerd.io` (undo with `apt-mark unhold`).
- **"Held back" packages** are normal. Ubuntu rolls some updates out in stages ("phased updates"),
  and they install in a later run.
- **Secure Boot:** if you turn Secure Boot on later, turn fwupd's Secure Boot updates back on with
  `sudo fwupdmgr reset-config fwupd`. The script leaves them alone while Secure Boot is on.
- **BIOS:** Lenovo does not offer the M710q BIOS through fwupd. Download it from Lenovo's support
  site and install it while you are at the machine.
- **Ubuntu Pro / ESM** (optional, free for up to 5 machines): `sudo pro attach YOUR-TOKEN`. Never
  put the token in this repository.

## Optional: run it on a schedule with Webmin

In Webmin, open **System → Scheduled Cron Jobs → Create a new scheduled cron job**:

- **Execute cron job as:** `root`
- **Command:** `/home/ubuntu/server-maintenance/maintain.sh`
- **When to execute:** for example weekly, at a quiet time

This runs the copy that is already on the server. Run `git pull` yourself when you change the script.
