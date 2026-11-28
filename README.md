# Pillar

Pillar is a small mod for the Discord iPhone app that adds **cosmetic changes
only**: themes, colors, and tweaks to how things look. You install it yourself,
on your own phone, on a copy of Discord you patch yourself.

**The quickest way to install** is the install page on the Pillar site
(`install.html` in `adynt8/prism-site`): it adds Pillar to your own IPA in
your browser, on the iPhone itself, with nothing to download or run. The
rest of this guide is for doing the same with the script on a computer.

Working on Pillar itself? See [DEVELOPING.md](DEVELOPING.md).

This guide is for the iPhone app. For Discord on a computer, see
[desktop/README.md](desktop/README.md) (early version, themes only).

## What Pillar does and doesn't do

Pillar **does**:
- Change how Discord looks, through small plugins (for example, tinting text).
- Keep its files in a `Pillar` folder you can see in the Files app.

Pillar **never**:
- Reads, stores or sends your Discord login or token. You sign in to Discord
  normally, and Pillar doesn't touch it.
- Sends messages or joins servers for you, or does anything by itself. No
  bots, no automation, no scraping. The one thing that changes anything on
  your account is the optional **Read All** plugin, and only when you tap its
  button: it marks your unread channels as read, the same as doing it by hand.
- Talks to any server of its own. The only things it downloads are its own
  code, from an address *you* put in its settings (and only if you do).

If anyone ever asks for your Discord token "to set up Pillar", it's a scam.

## Read this first: the risk

**Modifying the Discord app breaks Discord's Terms of Service.** Discord can
suspend or ban accounts that use client mods. Bans for purely cosmetic mods
are rare, but rare isn't never, and no one can promise it won't happen to
you. If losing your account would be a big deal, don't use Pillar, or try it on
a second account first.

Also:
- Sideloaded apps signed with a free Apple ID **stop opening after 7 days**
  unless SideStore or AltStore refreshes them. Refresh every few days.
- The patched app is separate from the App Store one and **doesn't update
  itself**. When Discord updates, you patch the new version yourself.
- **Don't share your patched IPA**, and don't download Discord IPAs from
  websites. Those sites are piracy, and their files can contain malware. Each
  person patches the copy from their own device. That's why you get a patch
  script, not an app.

## What you need

- A computer with **Python 3.8 or newer**. A Mac already has it (if not, run
  `xcode-select --install`). On Windows, install it from python.org.
- **SideStore or AltStore** set up on your iPhone (see their own guides:
  sidestore.io, altstore.io).
- A **decrypted Discord IPA**, dumped from a device you own. App Store apps are
  encrypted, and Pillar can't patch an encrypted one. The script checks this
  and stops with a clear message if yours is still encrypted.
- The **Pillar package** I sent you: `Prism.dylib`, `prism-patch.py`,
  `prism.js` and this README, all in one folder.

## Patch Discord

1. Put your `Discord.ipa` in the same folder as the Pillar files.
2. Open Terminal (Mac) or Command Prompt (Windows) in that folder and run:

   ```bash
   python3 prism-patch.py Discord.ipa --strip-extensions --embed-bundle prism.js
   ```

   On Windows, type `py` instead of `python3`.

   - `--strip-extensions` removes Discord's extras (share sheet, widgets,
     notification extensions). **Use it with a free Apple ID**: each extension
     counts against Apple's limit of 10 app IDs a week, and Discord has enough
     to hit it. You lose those extras, but chat and normal notifications still
     work.
   - `--embed-bundle prism.js` puts Pillar's code inside the app, so it works
     straight away with no setup.

3. When it says `✓ Done`, you'll have `Discord-Pillar.ipa` next to the original.
   The script never changes your original IPA and doesn't upload anything.

If it stops with an `✗` message, it says why (for example "still
FairPlay-encrypted"). Nothing is changed when it fails.

## Install it

**SideStore:** open SideStore → My Apps → **+** → pick `Discord-Pillar.ipa`.
**AltStore:** open AltStore → My Apps → **+** → pick `Discord-Pillar.ipa`.

If it asks whether to remove app extensions, say yes. The sideloaded copy
installs next to the App Store Discord, so sign in again in the new one.

The first time you open it, iOS may ask to let Discord find devices on your
local network. That's only for people developing plugins, so you can tap
**Don't Allow**.

## Using Pillar

Open Discord's settings (tap your avatar on the **You** tab, then the gear).
There's a **Pillar** section just below Account:

- **Plugins.** Tap **Browse plugins** to see what's available and install
  with one tap; each shows who made it. Installed plugins get an on/off
  switch, an options page and a Remove button, and update themselves when a
  new version is published. To start with:
  - **Member Count** shows a server's online and total members next to its
    name.
  - **Declutter** hides extras: the gift button, nameplates, avatar
    decorations, profile effects, server tags.
  - **Read All** adds a button that marks everything as read.
  - **Text Tint** gives uncoloured text an accent colour.
  - **Custom Font** swaps Discord's font for one built into iOS (code stays
    monospaced).
  - **Text Size** makes text bigger or smaller.

  The text plugins change Discord's menus, settings and other React Native
  text. On iPhone, Discord draws chat messages natively, so those may not
  change.
  Plugins are code running inside Discord, so only the ones I've reviewed
  and added are listed.
- **Themes.** Pick from the list; each shows who made it. Midnight (pure
  black), Nord, Catppuccin Mocha, Dracula and Rosé Pine come with Pillar, and
  more appear as they're added. Themes apply while Discord's own Appearance
  is set to a dark theme. Restart Discord after picking one so every screen
  picks it up.
- **Experiments.** Shows Discord's internal Experiments screen. It's off by
  default and asks before turning on. Changing experiments can break things,
  and using unreleased features is against Discord's Terms of Service, so
  leave it off unless you know what you're doing.
- **Export diagnostics.** Saves information for a bug report into the Pillar
  folder (see below).

## Settings and turning Pillar off

After the first launch, Pillar's folder is in **Files → On My iPhone → Discord
→ Prism**. `config.json` there has three settings:

```json
{
  "enabled": true,
  "devServerURL": "",
  "bundleURL": ""
}
```

- To **turn Pillar off** without reinstalling, change `true` to `false`, then
  force-quit and reopen Discord.
- Leave `devServerURL` empty; it's for development.
- If I give you a `bundleURL`, paste it here and Pillar will update its own code
  in the background. New versions apply the next time you open Discord.

If a plugin makes Discord crash as it opens, Pillar notices: after two crashes
in a row, the next launch starts in **safe mode** with plugins off and a
message saying so. Go to Pillar's settings, turn off or remove the plugin you
added last, and reopen Discord.

If Discord still crashes right when it opens, set `enabled` to `false` the same way
(the Files app works even when Discord won't open), then tell me.

## Updating

- **New Discord version:** dump the new IPA, run the same command again,
  install the new `Discord-Pillar.ipa`.
- **New Pillar version:** I'll send a new package; run the command again with
  the IPA you already have. (With a `bundleURL` set, small updates arrive on
  their own.)

## Reporting a bug

Message me (or open an issue, if you have access to the repo) with:

1. **What happened** and what you expected, and the steps to make it happen
   again.
2. **Versions:** Discord (Settings → scroll to the bottom), iOS, your iPhone
   model, SideStore or AltStore, and the Pillar package version (in its folder
   name, for example `Prism-0.1.0`).
3. **The patch script's output**, if the problem was while patching. Just copy
   everything it printed.
4. **Pillar's log files** (no computer needed). Reproduce the problem, then in
   the **Files** app go to On My iPhone → Discord → Prism and send me
   `prism.log` and `status.json`. If the problem is with the Pillar settings
   or a theme, also tap **Export diagnostics** in Pillar's settings and send
   the files in the `debug` folder.

   `prism.log` starts fresh every time Discord opens, so send it before you
   reopen Discord.

Before sending logs, skim them: they can include server or channel names you'd
rather not share. `debug/modules.json` only lists the names of Discord's code
modules, nothing about you or your messages. They never include your password or token, and I'll never
ask for either.
