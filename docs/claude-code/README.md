# Keep the Mac awake while Claude Code works

These [Claude Code hooks](https://code.claude.com/docs/en/hooks) turn on ChargeLimiter's **Prevent Lid Sleep** while Claude Code is working, so you can close the lid during a long task. They need ChargeLimiter 1.0.19 or later.

## What they do

| When | Prevent Lid Sleep |
| --- | --- |
| You send a prompt | On, with a 2-hour limit that is renewed while Claude works |
| Claude finishes, you press Esc, or the session ends | Off after 5 minutes, unless another session is still working |
| Claude finishes, but is waiting for a background task | Off after 30 minutes, unless Claude continues before that |
| A session crashes | Off when its limit ends, at most 2 hours later |

- The 5 minutes are there so that a conversation doesn't turn it off and on, with a notification, for every prompt.
- If you turned it on in ChargeLimiter's menu, the hooks leave it on. If you turn it off in the menu while Claude is working, it stays off until your next prompt.
- If ChargeLimiter isn't running, the hooks do nothing.
- When it turns off with the lid closed, macOS puts the Mac to sleep after its normal idle time.

ChargeLimiter shows a notification when the hooks turn it on, and another when the time limit ends. To hide the second one, turn off **Notifications › Keep Alive Timer Ended**.

## Install

Copy [`lid-awake`](lid-awake) to `~/.claude/hooks/`:

```shell
mkdir -p ~/.claude/hooks
cp docs/claude-code/lid-awake ~/.claude/hooks/
chmod +x ~/.claude/hooks/lid-awake
```

Then add it to these events in `~/.claude/settings.json`, next to any hooks you already have:

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }],
    "PostToolUse": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }],
    "Stop": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }],
    "StopFailure": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }],
    "Interrupt": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }],
    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "~/.claude/hooks/lid-awake hook", "timeout": 5 }] }]
  }
}
```

To remove it, delete those entries and the script.

## By hand

```shell
~/.claude/hooks/lid-awake on 30    # at least 30 minutes, also after Claude has finished (1 to 1440)
~/.claude/hooks/lid-awake off
~/.claude/hooks/lid-awake status
```

With the hooks installed, use this instead of opening `chargelimiter://` URLs yourself: the hooks don't know about a URL's time limit, and can cut it short when Claude finishes.

The limits are at the top of the script.
