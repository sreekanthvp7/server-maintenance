# Server maintenance

One script, `maintain.sh`, that keeps an Ubuntu LTS server up to date **without** upgrading it
to a new Ubuntu release. From a Windows PC, `windows\run-all.ps1` sets up new servers and updates
all of them in one run.

## What it does

Every step is safe to run again and again. A step that is already done is skipped.

1. **Turns off the "New release ... available" prompt** (`Prompt=never`), so the server stays on its
   current LTS release.
2. **Moves stray `*.bak-*` files** out of `/etc/apt/sources.list.d` to `/root/apt-sources-backup/`.
   This stops the `N: Ignoring file ...` notice.
3. **Attaches Ubuntu Pro** (extra ESM security updates) if the server is not attached yet and a
   token file is available. See [Ubuntu Pro](#ubuntu-pro) below.
4. **Installs all package updates** (`apt-get upgrade`, including new kernels and the ESM updates).
   Your existing config files are kept, and packages that are no longer needed (old kernels) are removed.
5. **Turns off fwupd's Secure Boot list updates (KEK, db, dbx), only if Secure Boot is disabled.**
   The Lenovo ThinkCentre M710q BIOS rejects these updates, and they do nothing with Secure Boot off.
   It also **reports real firmware updates** (BIOS, SSD) but never installs firmware. Do that yourself
   with `sudo fwupdmgr update`, when you can reach the machine.
6. **Says whether a reboot is needed.** It only reboots if you add `--reboot`.

Everything it prints is also saved to `/var/log/server-maintenance.log` (readable by root only).

## Zero-touch: all servers from Windows

`windows\run-all.ps1` does everything for each server in one run. For each server it:

1. Adds your SSH key, if you have one, so later runs need no SSH password.
2. Copies your Ubuntu Pro token to the server for this run only, if `pro-token.txt` exists.
3. On a **new** server: installs git and clones this repository. On a server that already has it:
   runs `git pull`.
4. Runs `maintain.sh`, which attaches Ubuntu Pro if needed and installs all updates.
5. Deletes the token copy from the server again.

### One-time setup on your PC

1. Download this repository (green **Code** button, then **Download ZIP**) and extract it, or `git clone` it.
2. In the `windows` folder, copy `hosts.example.txt` to `hosts.txt`. Put all your servers in it, one
   per line, for example `ubuntu@10.0.0.5`.
3. **For Ubuntu Pro:** create `pro-token.txt` in the same folder, with your token on the first line.
   Find the token at ubuntu.com/pro/dashboard.
4. **Recommended:** create an SSH key so you don't need to type the SSH password every time. Press
   Enter at each question:

```powershell
ssh-keygen -t ed25519
```

Git ignores `hosts.txt` and `pro-token.txt`, so your server addresses and token are never uploaded.

### Every time

In PowerShell, in the `windows` folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\run-all.ps1
```

| Command | What it does |
|---|---|
| `.\run-all.ps1 -Check` | Report only, on every server. Changes nothing |
| `.\run-all.ps1` | Set up new servers and update all of them |
| `.\run-all.ps1 -Reboot` | Same, and reboot the servers that need it |
| `.\run-all.ps1 -Server ubuntu@10.0.0.9` | Only this server (it does not need to be in `hosts.txt`) |
| `.\run-all.ps1 -AskProToken` | Ask for the Ubuntu Pro token now (typing hidden) instead of reading `pro-token.txt` |
| `.\run-all.ps1 -NoSshKey` | Do not add your SSH key to the servers |

(Put `powershell -ExecutionPolicy Bypass -File` in front of each one, as in the command above.)

**Adding a new server:** add its line to `hosts.txt` and run the script. Nothing needs to be done on
the server first, apart from the `ubuntu` user being able to use `sudo`.

**Passwords:** the first time, you type the server's SSH password and then its sudo password. After
your SSH key has been added, only the sudo password is asked. New servers are trusted automatically
the first time you connect. If a known server's identity ever changes, ssh stops and warns you.

## On a single server, by hand

```bash
git clone https://github.com/sreekanthvp7/server-maintenance.git ~/server-maintenance
```

```bash
cd ~/server-maintenance && sudo ./maintain.sh --check
```

Then, every time:

```bash
cd ~/server-maintenance && git pull && sudo ./maintain.sh
```

| Command | What it does |
|---|---|
| `sudo ./maintain.sh --check` | Report only: shows what is pending and changes nothing |
| `sudo ./maintain.sh` | Apply everything |
| `sudo ./maintain.sh --reboot` | Apply everything, then reboot in 1 minute if an update needs it |
| `sudo ./maintain.sh --no-autoremove` | Apply, but keep packages that are no longer needed |
| `sudo ./maintain.sh --pro-token-file FILE` | Also attach Ubuntu Pro with the token in FILE, if not attached |

## Ubuntu Pro

The token is **never** stored in this repository: the repository is public, and anyone with the
token could attach their machines to your subscription. `maintain.sh` attaches a server that is not
attached yet, using the first of these that it finds:

1. The file given with `--pro-token-file` (`run-all.ps1` uses this to send `pro-token.txt` for one
   run only, then deletes it from the server).
2. `/etc/server-maintenance/pro-token`, if you want to keep the token on a server (root-only):

```bash
sudo install -d -m 700 /etc/server-maintenance
```

```bash
sudo nano /etc/server-maintenance/pro-token
```

```bash
sudo chmod 600 /etc/server-maintenance/pro-token
```

The token is passed to `pro attach` through a temporary file that only root can read, which is
deleted straight away. It is never written to the log or put on a command line. Without a token,
attach a server yourself with `sudo pro attach`. It shows a code to enter at ubuntu.com/pro/attach.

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
To attach Ubuntu Pro from a scheduled run, keep the token in `/etc/server-maintenance/pro-token`.
