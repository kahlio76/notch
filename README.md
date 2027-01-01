# Notch

A native macOS notch panel: Spotify with live lyrics, weather, volume, brightness, a whole-Mac
dark/light switch, peeks, Claude Code status with approve/deny, and what Codex and Grok Bot are working on.
Codex activity is read from the rollout logs in `~/.codex/sessions`; when Claude Code and Codex both work, the
collapsed notch shows two grids, orange for Claude and white for Codex.

When Claude Code, Codex or Grok Bot runs out of usage, the notch drops a banner with the reset time, and
another when that time passes. Claude's limit comes from the "You've hit your … limit · resets …" line in
its transcripts, Codex's from the rate-limit windows in its rollout logs, and Grok's from its cached weekly
usage. `Notch --usage` prints what each reader sees.

The agents card shows a usage meter per agent: how much of the fuller window (5-hour or weekly) is used and
when it resets. Codex and Grok numbers come from the same files. Claude Code only hands its percentage to a
status line script, so the installer sets `notch-hook --statusline` as the status line (printing nothing) unless
you already have one; the desktop app doesn't run status lines, so there Claude's meter only fills when a limit
is hit. Codex also gets a done banner with the start of its final message when a task finishes.
Claude Code's done banner stays away while the Claude app is in front.

```bash
scripts/install.sh    # build, install to /Applications, add Claude Code hooks, launch
scripts/uninstall.sh  # remove the app, its hooks and ~/.notch
swift test
.build/debug/Notch --snapshot /tmp/notch   # render every state to PNGs
```

Settings (city, coordinates, units, pinned apps) are in `~/.notch/config.json`; restart Notch after editing.
Lyrics come from lrclib.net and weather from open-meteo.com. Neither needs a key.

`notch-hook` never decides anything on its own. If the app isn't running or nobody answers within
110 s, it exits silently and Claude Code shows its usual prompt.

When Claude asks a multiple-choice question (AskUserQuestion), the notch shows each question with its
options as buttons, also on ⌃⌥1 to ⌃⌥4. Multi-select questions take ⌃⌥↩ to submit. The picks go back
as the tool's `answers`, the same way Claude Code's own prompt fills them in. "In Claude" (⌃⌥N) hands
the question back, for typing an answer that isn't on the list. Questions with more than four options,
and ExitPlanMode, always stay in Claude Code.

Notifications can come down from the notch instead of sliding in from the side. Give Notch Full
Disk Access so it can read the database Notification Center keeps, then in System Settings →
Notifications set an app's alert style to None while leaving "Show in Notification Center" on.
Clicking one opens its app. macOS writes each notification a few seconds after it arrives, so they
land in the notch a moment later than a banner would. To turn this off, set `"notifications": false`
in `~/.notch/config.json` and restart Notch.

The first install keeps the original settings at `~/.claude/settings.json.before-notch`.

## Calls

During a Discord or FaceTime call, the left side of the notch shows who's talking, and the open panel lists
everyone with a green ring around whoever is speaking. When someone joins or leaves your Discord call, the notch
peeks with their picture, except in channels of more than 10 people or when they drop out and come right back.

**Discord** shares this only with apps you register yourself, so it needs a free application ID:

1. Create an application on the [Discord developer page](https://discord.com/developers/applications).
2. Under **OAuth2**, turn on **Public Client**, add the redirect `http://127.0.0.1`, and save.
3. Copy the **Application ID** from **General Information**.
4. In the notch's gear menu, choose **Connect Discord…**, paste it, and approve the request in Discord.

The sign-in is kept in the Keychain. Notch never needs your password, a bot token or the client secret.

Click your own picture to mute or unmute yourself. Discord asks you to approve that the first time. Discord undoes
what an app changed when that app goes away, so **quitting Notch can unmute you** if you muted yourself here.

**FaceTime** has no way to ask who is on a call, so Notch goes by sound: the call's audio is "Them" and your
mic is "You". A group call can't be split into people, and you still light up if you talk while muted.
Loudness is all it reads, and nothing is recorded. macOS asks for the microphone on the first call.

## Time to leave for class

When it's time to walk to your next class, a small countdown to its start sits beside the notch, then goes away
when class begins. It turns orange once the walk takes longer than the time left,
and opening the panel shows the class and room. Classes come from the Mac's
calendars: any event with a course number in its title ("BIOL 11000") and a building as its location.

The walk is Apple Maps' time from your last class's building, so those building names go to Apple. Two classes
in a row in one building show nothing. After more than 90 minutes free it starts from `home` in
`~/.notch/config.json` (a building name), or assumes 15 minutes without one.

## Due next

When something in TickTick is due within 24 hours, the open panel shows a line for the soonest one. The circle
checks it off (click again within 3 seconds to take it back), and the title opens it in TickTick. There are no
notifications, overdue tasks stay out, and with nothing due there's no line. It asks the TickTick app for its
tasks when you open the notch, so TickTick has to be running. TickTick
uploads a task you check off here the next time you open it.

## Where the music is playing

Beside the music controls is the speaker, headphones or phone in use. Click it to switch to another of the Mac's
outputs, which moves all of the Mac's sound, not just the music.

To switch to your phone and other Spotify devices, and see their names, connect your Spotify account. It takes
Spotify Premium and a free client ID:

1. Create an app on the [Spotify developer dashboard](https://developer.spotify.com/dashboard) with the redirect URI
   `http://127.0.0.1:43117/callback`. If it asks which APIs you'll use, pick **Web API**.
2. Copy the **Client ID** from the app's page.
3. Click the output label, choose **Connect Spotify…**, paste it, and approve Notch in your browser.

The sign-in is kept in the Keychain and Notch never needs the client secret. Spotify ends it after six months, and
then you connect again. A phone is only listed while its Spotify app is open. TVs and
speakers are in a submenu, because on shared Wi-Fi they may not be yours.

The account also adds:

- **A heart** that puts the song in your Liked Songs, or takes it out. If you connected before the heart existed,
  the first click asks for approval again in your browser.
- **Up next**: hold the mouse over the album art to see the next three songs.
- **Play here**: connect headphones to the Mac while your phone is playing, and the notch offers for a few seconds to
  move the music over. Spotify has to be open on the Mac.

Without an account you still get the progress bar, which you can drag, and the battery of Bluetooth headphones,
which replaces their name once an earbud is under 20%.

Without an account, music that's playing but silent on this Mac just says "Phone", even if it's on a TV.

## Volume mixer

The sliders button in the panel sets the volume of each app that has played sound. macOS has no per-app volume,
so a turned-down app is tapped, silenced and played back quieter through Notch. Apps at 100% aren't touched,
and everything returns to normal if Notch quits. FaceTime is left out, because replaying a call would get in
the way of its echo cancelling.

## The panel that opened from the wrong place

While using an early build, I noticed the panel sometimes grew from a point in the middle of nowhere instead of out of
the notch. It happened about half the time, which suggested a timing problem.

Recording repeated opens and measuring the shape's edges frame by frame never caught it, so **the cause below is
inferred from the code, not proven**. The shape stayed centered horizontally in every frame, which ruled out the window
drifting sideways.

The likely cause: the window resized to fit each state, on a separate main-thread hop from the SwiftUI update that
animated the shape. When SwiftUI went first, the content was briefly larger than its window, and a hosting view centers
oversized content, so the animation would start from the wrong place. The blur transition also scaled content from the
panel's center.

The fix was to stop resizing:

- The window is now one fixed size that fits the largest panel, so there is nothing to race.
- `sizingOptions = []` stops the hosting view from resizing the window to fit its content.
- The window ignores the mouse outside the drawn shape, so clicks around the notch still reach other apps.
- The transition scales from the top edge instead of the center.

After the change, ten randomized opens all grew from the notch, clicks passed through correctly, and the bug stopped
appearing in normal use. This repo's history was split into feature steps after the fix, so the earlier resizing
version isn't in it.
