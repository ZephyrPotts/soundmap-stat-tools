# Soundmap Stat Tools

A Mac app that plays the quest grind in **Soundmap** for you. It reads the game window, finishes merge quests, claims rewards, handles trades and keeps going until you stop it.

> **Unofficial.** This project isn't affiliated with or endorsed by Soundmap. Automating a game can break its terms of service and put your account at risk. Use it at your own risk.

![Quests on autopilot: the game's reward card next to the app's Dashboard](docs/promo-quests.jpg)

## What it does

- **Quests:** opens each merge quest, adds songs the game already lists for it (commons first), unlocks it, opens the reward drop and collects the song. It claims finished (✓) quests as it comes across them, and does the cheapest quests first.
- **Memory:** remembers which quests it couldn't do and why, then re-tries them when a new song arrives or after a few minutes.
- **Trades:** accepts fair trade offers in your inbox (same number of songs, same-or-better rarity, 2-for-1 in your favour) and declines unfair ones. A shiny counts as worth more than any normal Common, Uncommon or Rare, and Epic, Lyrics and the other special rarities rank above those.
- **Valuable songs:** spots shinies by their glow, and Epic, Lyrics, Radiant, Moment and Exclusive by name. It never trades, merges, posts or sells them, and notifies you when you get one.
- **Error popups:** closes “Network request failed”, “There was an issue” and other error popups with OK or Understood, and waits longer after each connection error. It pauses and tells you when a popup needs you (an update or sign-in).
- **Patience:** waits for the game to react and finish loading after every tap. Pick Fast, Balanced or Patient under Dashboard → Speed.
- **Market offers:** posts Common/Uncommon songs on a schedule you choose, as many per visit as you set.
- **Trader+ (Super Trader Boost):** re-rolls quests until they become “Trade with ≤ N people”, using Soundmap's unlimited re-roll popup. With **Finish first** on, it completes merge quests you have the songs for before re-rolling.
- **Learning:** when a button doesn't respond, it tries a slightly different spot and remembers what worked.
- **Drops mode:** opens map drops within a coin budget and the rarities you choose.
- **Dashboard:** shows the current quest's progress, a countdown to the next action, quests per hour, pictures of every reward collected this session, and a summary of the last run.
- **History:** a 14-day chart, recent runs and your valuable songs on the Collection page.
- **Schedule and menu bar:** stop after N quests or at a set hour, start at a set hour, and control the bot from the menu bar.
- **Updates:** tells you when a new version is on GitHub. The check only asks GitHub for the latest release number; nothing about you is sent.
- **Extras:** a desktop widget (build from source), notifications, and a built-in guide.

## New in 1.1

![Your week: a Christmas event prize in the game next to the app's weekly recap card](docs/promo-week.jpg)

- **Your week:** a recap card on the Stats page with the last 7 days' quests, songs merged, XP, drops, trades, coins and event prizes, plus a collage of your best pulls. Save it as a picture.
- **XP tracker:** a small circle on the Dashboard shows your level and how far you are to the next one, from a screenshot of your Level screen. It counts XP from quests, trades and pulls, spots Double XP events on its own, and forecasts when you'll level up.
- **Event prizes:** handles seasonal event screens (like Christmas ornaments) and records what you won on the Stats page.
- **Smarter quests:** re-rolls instead of backing out of quests you can't finish, learns which kinds of quest you rarely have songs for and leaves them for last, and remembers artists whose catalog is full or nearly full.
- **Pull timeline and artist meters:** every recent drop as a bar coloured by rarity, and a meter for each artist near a full catalog.
- **Showcase looks:** Epic, Moment, Lyrics, Edition and shiny cards each get their own effect, and Epics and Moments keep their tall shape.
- **Run health and self-recovery:** each run gets a health score, and after a refused tap the bot can close the screen and carry on by itself (shop and payment screens are always left to you).
- **Self-check:** re-reads saved game screenshots after every build, so a change that breaks screen reading shows up before a live run.
- **Backups:** your stats, showcase, XP and settings are zipped automatically when a new version opens, or any time from Settings.
- **Phone alerts:** optional alerts on your phone through the free ntfy app. Off until you pick a topic.
- **Now playing background:** optionally colours the app's background from the cover of the song playing in Music or Spotify.
- **Snow theme:** pixel snow, Christmas lights and falling snow until January 1, 2027.

![Use your Mac while it runs: the game's quest list next to the running Dashboard](docs/promo-background.jpg)

- **Use your Mac while it runs:** with **Background clicks** on, taps go straight to iPhone Mirroring while it stays behind your other windows. Your pointer doesn't move and the app you're using stays in front. Scrolls and swipes still need the mouse, so **Share the mouse** waits until you stop moving it or typing, then puts your pointer and app back.

![Trader+ re-rolls: Soundmap's unlimited re-roll popup next to the Dashboard](docs/promo-trader.jpg)

![Trading: a trade offer in the inbox next to the Dashboard](docs/promo-trading.jpg)

![Drops mode: a drop's reward card next to the coin count](docs/promo-drops.jpg)

## Safety rules it always follows

- **Gems, diamonds and money:** never spent. Every tap is checked first: it won't tap anything on a row with a gem/diamond price, a currency price, or words like Buy, Shop or Loot Box, and it pauses if a shop or payment screen opens.
- **Coins:** never spends them on quests. It only opens free “Open drop” rewards.
- **Quest rewards:** collected, never sold — except, if you switch it on, plain Common/Uncommon/Rare rewards from an artist whose whole catalog you already have (never a shiny or Epic).
- **Popups:** only presses buttons that close a popup. Never one that buys, sells, trades, signs in or updates.
- **Shinies:** never trades, merges, posts or sells a shiny. It spots them by the glowing ring around the rarity chip (a dark pill with a bright ring that fades out), remembers them between runs, and leaves alone any song or trade it isn't sure about.
- **Trades it can't read:** never declines a trade it couldn't fully read.
- **Re-roll:** never presses Re-roll unless you've turned Trader+ on.
- **Phone gestures:** never taps the iPhone home bar, which would close the game.
- **Getting lost:** if it can't find its way back to a known screen after 12 tries, it pauses instead of guessing, and saves the last few screens to the debug folder.
- **New installs:** everything that sells, trades, posts or spends starts **off**. You switch on what you want. That includes selling plain Rares and switching to Drops during Double XP.
- **Background taps:** held while you're typing, because the game briefly receives the keyboard during each tap.

## Requirements

- **Mac:** macOS 14 or later.
- **Soundmap**, running either:
  - through **iPhone Mirroring** (macOS 15+ with an iPhone on iOS 18+), or
  - as the iPhone/iPad app on an Apple-silicon Mac.
- **Language:** the game must be in English. The bot reads on-screen text.

## Install

1. Download `Soundmap-Stat-Tools-x.y.z.dmg` from [Releases](../../releases) and open it.
2. Drag **Soundmap Stat Tools** onto the **Applications** folder in the window that opens, then eject the disk. (A `.zip` of the app is there too, if you'd rather unzip it yourself.)
3. Open it. The app isn't notarized by Apple, so macOS blocks it the first time. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
4. Give it the two permissions it asks for:
   - **Screen Recording:** so it can see the game window. It only captures that window.
   - **Accessibility:** so it can tap and scroll in the game, and so its keyboard shortcuts (Esc to stop, ⌘9 to pause) work from any app.
5. In **Settings → Advanced → Game window**, choose **iPhone Mirroring** if that's how you play.

### If the permissions are on but the app still asks

- **Opened from Downloads:** macOS won't keep permissions for an app opened straight from Downloads. Move it to Applications and open it from there.
- **After an update:** macOS remembers permissions per copy of the app, so the switch you see in System Settings can belong to the old version. Press **Reset and ask again** in the app's banner, switch both permissions on again, then press **Relaunch**.
- **By hand:** in **System Settings → Privacy & Security**, select Soundmap Stat Tools under **Screen Recording** and **Accessibility**, remove it with **–**, then open the app again.

## Use

1. Open Soundmap on the map screen.
2. Choose **Quests** or **Drops** and press **Start**.
3. Press **Esc** anywhere to stop, or **⌘9** to pause and resume. A paused run turns yellow and carries on from the same step. Change the shortcuts, or add ones for starting a mode, checking the inbox or posting offers, in **Settings → Shortcuts**.

Check the **Settings** tab before your first run. Selling, trading, market offers and Trader+ each have their own switch.

## Build from source

You need the Xcode command line tools (`xcode-select --install`).

The code is in `Sources/`, one file per part (screen reading, safety, quests, trades, pages…). `polish.swift` holds optional UI touches and can be deleted. Spanish text is in `Resources/es.lproj`.

```bash
git clone https://github.com/ZephyrPotts/soundmap-stat-tools.git
cd soundmap-stat-tools
./build.sh --install
```

- **Widget:** the desktop widget is included when an *Apple Development* certificate is in your keychain. A free Apple account in Xcode gives you one.
- **Team ID:** read from the certificate automatically. Set `TEAM_ID=XXXXXXXXXX ./build.sh` to choose a different one.
- **No certificate:** the app is signed ad hoc and the widget is left out.
- **Release files:** `./build.sh --release` makes the disk image and the zip for a GitHub release in `dist/`. Finder lays out the disk image window, so macOS may ask once to let your terminal control Finder.
- **Release signing:** run `tools/make_release_cert.sh` once. It adds a self-signed "Soundmap Stat Tools Release" certificate to your login keychain, and release builds are signed with it. Because that signature stays the same, people keep their permissions when they update. Back the certificate up from Keychain Access: a new one means everyone allows the permissions once more.

## Known limits

- **Screen layouts:** tuned and tested on one iPhone. Other screen sizes may misread some screens.
- **Reading mistakes:** text reading can misread names or numbers. The bot double-checks anything it's about to merge, sell or trade, and skips what it isn't sure about.
- **Speed:** game animations limit it, at roughly 5 seconds per quest at best.
- **Game updates:** a change to Soundmap's layout can break it until the bot is updated.
- **Background clicks:** use private macOS functions, so a macOS update may stop them working. If taps stop reaching the game, the bot switches to normal clicks for the rest of the run. iPhone Mirroring doesn't accept scrolls or swipes in the background.

## Reporting a problem

The bot saves what it saw when something unexpected happens:

- `~/Library/Application Support/Soundmap Stat Tools/log.txt` is the activity log.
- `~/Library/Application Support/Soundmap Stat Tools/debug/` holds screenshots, each with a `.txt` file of the text it read.

Attach the matching screenshot and a few log lines to your [issue](../../issues/new/choose). Blur out any usernames you don't want public.

## License

[MIT](LICENSE)
