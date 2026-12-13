# Night Shift cards

Daily Story cards for a build-in-public series about a futures bot trading a prop-firm evaluation.

- `server/` runs on the trading machine. `install.ps1` is pasted once; it schedules `export.ps1`, which sends the
  closed trades (time, market, side, size, risk, result, setup score) to a private repo every 10 minutes, and the
  bot's 1-minute candle files and fill prices (for the trade charts in the videos) once a day's file is complete.
  No account names or other details leave the machine.
- `pipeline/daily.py` turns that log into the day's card(s) from `story/story.html`, then reads back what was drawn
  (every row, both totals, the disclaimer, nothing outside the Story safe area) and refuses to post if anything differs.
  `stage_cards.py` and `post_story.py` publish the checked cards here and post them to the Instagram Story through Buffer.
- `setup/daily-story.yml` is the GitHub Actions workflow that runs all of it after the 17:00 ET close on weekdays.
- `cards/` holds every card that was posted.

Results are before fees. Not financial advice. Futures trading is risky and most traders lose money.
Results are from a prop-firm evaluation account.
