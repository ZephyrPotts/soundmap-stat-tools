# Changelog

## 1.0.1 — patience and error popups

- **Error popups:** handles “Error — Network request failed”, “There was an issue”, “Something went wrong” and other error popups. The bot reads what the popup is about, then presses only a button that closes it (OK, Understood, Close, Try again…). It never presses one that spends, sells, trades, signs in or updates.
- **Connection trouble:** after a network error the bot waits before carrying on, longer each time (3 s up to 2 min). After 8 errors in 5 minutes it pauses and notifies you. Update, sign-in and maintenance popups pause the run too, so you can deal with them.
- **Patience:** every tap now waits for the game to react and for the next screen to finish loading before the bot acts again. Choose **Fast**, **Balanced** or **Patient** under Dashboard → Speed.
- **Market offers:** posts the full number of offers you set. It waits for your songs to load, waits until each added song shows in the offer before tapping again, and takes out an extra song with its ✕ instead of giving up on the visit.
- **Quest rewards are kept:** the bot no longer sells a quest reward when its artist is close to the next tier. The setting is gone; quest rewards are always collected.
- **Dashboard:** a Speed control, more choices for offers per visit (up to 20), a count of error popups handled, and a countdown while the bot waits out a connection problem. A Pause button sits in the toolbar while a run is going.
- **Permissions:** if Screen Recording is switched off mid-run, the run stops with a clear message instead of filling the log with errors.

## 1.0.0 — first public release

- **Quests:** merges quests cheapest first, claims ✓ quests as it passes them, opens reward drops and saves a picture of each reward.
- **Quest memory:** remembers which quests can't be done yet and re-tries them when a new song arrives.
- **Trades:** accepts fair inbox trades and declines unfair ones; posts Common/Uncommon market offers on your schedule.
- **Trader+:** re-rolls quests into “Trade with ≤ N people” using Soundmap's unlimited re-roll popup.
- **Shiny protection:** spots shinies by their glow and never trades, merges, posts or sells them.
- **Dashboard:** current quest progress, countdown to the next action, quests per hour and reward pictures; optional desktop widget.
- **Safe first run:** selling, trading, market offers and paid drops all start off.
- **Pause:** ⌘9 (or the Pause button) holds a run where it is and turns the status yellow; press it again to carry on.
- **Keyboard shortcuts:** pause, stop, start quests or drops, check the inbox now and post offers now, from any app. Change them in Settings → Shortcuts.
- **Error popups:** presses Understood on Soundmap's “There was an issue” popup instead of stalling.
- **Valuable songs:** a shiny you're offered counts as worth more than any normal Common, Uncommon or Rare; you're notified when you get a shiny, Epic, Lyrics or other special song.
- **Drops:** never taps Open twice for one drop, and counts what was really spent.
- **Install:** a drag-to-Applications disk image; releases keep the same signature so permissions survive updates, and the app can reset stale permissions itself.
