# Avatar: a floating presence for your Claude chats

Status: draft, waiting for approval. Size: a project (Mac app, server, hook).

## Why
You want to sense Claude itself while it works: what it's doing across every chat, and how that feels. It isn't a
status light. One being, always on screen, silent, comfortable to look at all day.

## Goals
- One avatar for all Claude chats, never one per chat.
- The body shows real activity. The face and colour show a feeling the agent chose itself.
- No text, no sound. Draggable, closable, easy to bring back.
- Restful: soft light, slow motion, no flicker.

## Non-goals (first version)
iPhone, Windows and web versions; choosing between characters; feelings from agents other than Claude Code.

## It has failed if
It distracts you, shows a mood that nothing real caused, or is one more thing you must check.

## Approaches
1. **Light in dark glass, drawn with Metal, inside the Mac app (picked).** Eyes and one strand of light per working
   chat. No new packages; works on macOS 14. Feelings are subtler than on a face with a mouth.
2. **Clay character (SceneKit).** Built and tested, then retired by the owner: cute, but could belong to any app.
   Apple is also moving developers off SceneKit.
3. **Separate app.** Keeps Hailback smaller, but repeats its session polling, settings and signing.

## What you see
| Real event | Body |
|---|---|
| Nothing running | Half-closed eyes, slow drift |
| Nothing running, a chat waits on you | Eyes open, looks towards your pointer |
| Working, no tool running | Looks up; strands weave and loosen |
| Reading or searching | Eyes scan |
| Running or editing | Eyes down; strands ordered |
| Three or more chats working | All strands bright, up to five |
| A tool failed in the last 6 s | Dims, sinks |
| A chat finished | Smiling eyes, 6 s |
| A chat starts to need you | Comes closer with a slow ring, 12 s |
| A chat needs approval | The same, until answered |

Order when several are true: approval, just finished or just needs you, failed, three or more working, one or two
working, nothing running.

Feelings: curious, delighted, proud, amused, warm, unsure, concerned, determined. The newest one from any chat wins
and fades over 4 minutes.

## How it works
- **Mac app:** new `Avatar.swift` (Metal view, moods, settling) and `AvatarPanel.swift` (floating panel). It asks
  `/api/avatar` once a second while it shows.
  - Click opens the chat behind the current mood. Drag moves it, and the place is remembered. ✕ on hover hides it.
  - "Show Avatar" goes in the menu bar menu and in Settings; the choice survives a restart. Off by default.
- **Server:** `/api/avatar` gives each Claude chat's state, running tool, last failure and feeling. It's separate from
  `/api/sessions` because that also asks the Terminal app about its tabs and can take seconds. (Changed after the first
  live check: the avatar lagged, and showed "reading" while the agent was thinking.)
- **Feelings:** `tools/feel.py <session> <feeling> [strength]` writes one small file per chat under
  `~/.config/hailback/feelings/`. Files older than a day are removed.
- **Asking for feelings:** `tools/voice_hook.py` already adds a note only while read-aloud is on. It gets a second note,
  sent only while the avatar is shown: set a feeling when something really changes, at most a few times per task, and
  never make one up. No change to anyone's CLAUDE.md, and no extra tokens while the avatar is hidden.

## Comfort rules (checked by a test)
- No spot changes brightness by 10% or more over 3 times a second. Prototype: 1.5 at most.
- Average light stays under 5% of a white screen. Prototype: 2-4%.
- Settles within 10 s of a change. Dimmer 20:00-07:00. Follows Reduce Motion.
- Stops drawing when covered or hidden. Target: under 5% of one core. Prototype: about 3%.

## Testing
- Mood order: the prototype's 12-step, three-tab simulation, kept as a repeatable check.
- Server fields and the hook: new `tools/test_avatar.py`.
- By hand: a real mouse drag, click and close; two displays; full screen; restart; light and dark wallpapers.
- Add lines to `qa/regression.md`.

## Rollback
Turn off "Show Avatar". The hook note and the drawing both stop.

## My calls, please check
- It's called "Avatar" in the app, because this repo is public and Claude is Anthropic's name.
- Off by default for other people who use Hailback.
- Clicking opens a chat (the prototype only smiles).
- Closing the avatar hides it until you turn it back on.
