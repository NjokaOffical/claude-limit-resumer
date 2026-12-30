# Claude Limit Resumer

For people who leave several Claude Code chats running in the **Claude desktop app on Windows** and come back to find them all stopped by the usage limit.

It notices when a chat is cut off, reads the exact time the limit resets, and shortly after that sends every cut-off chat a phrase you choose. 100% vibe-coded with Claude.

## Use it

1. Download this repo (Code > Download ZIP) and unzip it.
2. Double-click **Start Limit Resumer.cmd**. There is nothing to install.
3. Type your phrase in the window. It is saved as you type. The first time, it also asks if you want a desktop shortcut.
4. Leave the window open, and leave the computer on and **unlocked**.

If you move the folder, delete the shortcut and add it again from the window, since it points to the old place.

Close the window or press **Stop** and no chat will be messaged.

## What it does

- Works for the 5-hour limit and the weekly limit.
- Only messages chats that are still cut off. If you, or the app itself, already got a chat going again, it is left alone.
- Sends about 20 seconds after the reset. The Claude app has its own auto-continue for 5-hour limits that acts after about 95 seconds, so your phrase gets there first and the app then stays quiet.
- Waits until nobody has touched the keyboard or mouse for 8 seconds, so it does not type over you.
- Tries a chat up to three times, then gives up and says so in the log.

## Good to know

- It works by opening the chat in the Claude app and typing, so the Claude window comes to the front when it sends. It cannot type on a locked screen; it waits and sends once you unlock.
- It presses Enter only when the right chat is open, its message box has the focus, and the box holds exactly your phrase. It never answers permission prompts.
- A chat with an unsent draft in its message box is not touched.
- Chats in a terminal, in the cloud or over SSH are not covered, and neither are archived chats.
- It reads files the Claude app keeps on your computer and sends nothing anywhere else. An app update could change those files or the window and break it.
- Resumed chats use up your new limit, as if you had typed the phrase yourself.

## Settings

`settings.json` appears next to the program once you change the phrase or answer the shortcut question.

| Setting | Meaning | Default |
|---|---|---|
| `phrase` | What is sent | "My usage limit was hit and cut you off, but it has reset now, so please find where you stopped and resume from there." |
| `delaySeconds` | How long to wait after the reset | 20 |
| `idleSeconds` | How long the keyboard and mouse must be quiet | 8 |
| `maxLateHours` | Leave a chat alone if its limit reset longer ago than this | 12 |
| `askShortcut` | Ask about a desktop shortcut when the window opens | true, until you answer |

## From a terminal

```powershell
.\LimitResumer.ps1 -Status              # list the chats and what would happen to each
.\LimitResumer.ps1 -Rehearse local_...  # type the phrase into a chat, then erase it
.\LimitResumer.ps1 -SendNow local_...   # send the phrase to a chat now
powershell -ExecutionPolicy Bypass -File tests\run-tests.ps1
```

This is not an Anthropic product.
