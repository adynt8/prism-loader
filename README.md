# Prism

Prism is a small mod for the Discord iPhone app that adds **cosmetic changes
only**: themes, colors, and tweaks to how things look. You install it yourself,
on your own phone, on a copy of Discord you patch yourself.

Working on Prism itself? See [DEVELOPING.md](DEVELOPING.md).

## What Prism does and doesn't do

Prism **does**:
- Change how Discord looks, through small plugins (for example, tinting text).
- Keep its files in a `Prism` folder you can see in the Files app.

Prism **never**:
- Reads, stores or sends your Discord login or token. You sign in to Discord
  normally, and Prism doesn't touch it.
- Sends messages, joins servers or does anything else on your behalf. No bots,
  no automation, no scraping.
- Talks to any server of its own. The only things it downloads are its own
  code, from an address *you* put in its settings (and only if you do).

If anyone ever asks for your Discord token "to set up Prism", it's a scam.

## Read this first: the risk

**Modifying the Discord app breaks Discord's Terms of Service.** Discord can
suspend or ban accounts that use client mods. Bans for purely cosmetic mods
are rare, but rare isn't never, and no one can promise it won't happen to
you. If losing your account would be a big deal, don't use Prism, or try it on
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
  encrypted, and Prism can't patch an encrypted one. The script checks this
  and stops with a clear message if yours is still encrypted.
- The **Prism package** I sent you: `Prism.dylib`, `prism-patch.py`,
  `prism.js` and this README, all in one folder.

## Patch Discord

1. Put your `Discord.ipa` in the same folder as the Prism files.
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
   - `--embed-bundle prism.js` puts Prism's code inside the app, so it works
     straight away with no setup.

3. When it says `✓ Done`, you'll have `Discord-Prism.ipa` next to the original.
   The script never changes your original IPA and doesn't upload anything.

If it stops with an `✗` message, it says why (for example "still
FairPlay-encrypted"). Nothing is changed when it fails.

## Install it

**SideStore:** open SideStore → My Apps → **+** → pick `Discord-Prism.ipa`.
**AltStore:** open AltStore → My Apps → **+** → pick `Discord-Prism.ipa`.

If it asks whether to remove app extensions, say yes. The sideloaded copy
installs next to the App Store Discord, so sign in again in the new one.

The first time you open it, iOS may ask to let Discord find devices on your
local network. That's only for people developing plugins, so you can tap
**Don't Allow**.

## Settings and turning Prism off

After the first launch, Prism's folder is in **Files → On My iPhone → Discord
→ Prism**. `config.json` there has three settings:

```json
{
  "enabled": true,
  "devServerURL": "",
  "bundleURL": ""
}
```

- To **turn Prism off** without reinstalling, change `true` to `false`, then
  force-quit and reopen Discord.
- Leave `devServerURL` empty; it's for development.
- If I give you a `bundleURL`, paste it here and Prism will update its own code
  in the background. New versions apply the next time you open Discord.

If Discord crashes right when it opens, set `enabled` to `false` the same way
(the Files app works even when Discord won't open), then tell me.

## Updating

- **New Discord version:** dump the new IPA, run the same command again,
  install the new `Discord-Prism.ipa`.
- **New Prism version:** I'll send a new package; run the command again with
  the IPA you already have. (With a `bundleURL` set, small updates arrive on
  their own.)

## Reporting a bug

Message me (or open an issue, if you have access to the repo) with:

1. **What happened** and what you expected, and the steps to make it happen
   again.
2. **Versions:** Discord (Settings → scroll to the bottom), iOS, your iPhone
   model, SideStore or AltStore, and the Prism package version (in its folder
   name, for example `Prism-0.1.0`).
3. **The patch script's output**, if the problem was while patching. Just copy
   everything it printed.
4. **Logs**, if you have a Mac: plug in your iPhone, open **Console.app**,
   select your iPhone in the sidebar, click **Start**, type `Prism` in the
   search box, reproduce the problem, then select all and copy. If you're on
   Windows, describe what happened and when; that's fine too.

Before sending logs, skim them: they can include server or channel names you'd
rather not share. They never include your password or token, and I'll never
ask for either.
