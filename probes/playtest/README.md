# Arcade Playtest

Install into the BeamNG user folder (`current/`), optionally supplying a directory of game suites:

```sh
probes/playtest/install.sh --suites path/to/suites path/to/current
```

Reinstall with the same command after editing a suite. Remove the installed files with `probes/playtest/install.sh --remove path/to/current`. The installer records its files and refuses to replace files it does not own.

Add the Arcade Playtest UI app in BeamNG, then start a suite with one console line:

```lua
extensions.load("arcadePlaytest"); arcadePlaytest.run("example")
```

The app displays the current step description, live status, time left and the latest FAIL or SKIP line with its reason, which stays until the next PASS, FAIL or SKIP. It asks for Pass, Fail or Skip when a human judgment is needed. Refresh retrieves the current status. Results are logged with the `arcade-playtest` tag and written to `settings/arcade-playtest/example.txt`; each run replaces the previous file. Lines include PASS, FAIL, SKIP and NOTE, followed by summary counts. A run survives a level change; `arcadePlaytest.stop()` or `extensions.unload("arcadePlaytest")` ends it.

A suite is a Lua file named with letters, digits or underscores. It returns a step list or a function receiving the helpers. For example:

```lua
return function(h)
  return {
    h.action('request state', function(ctx)
      ctx.send('game:requestState', {})
      ctx.note('Requested game state')
    end),
    {name='settle', description='Wait for game state', timeout=10,
      enter=function(ctx) ctx.listen('game:state') end,
      poll=function(ctx)
        ctx.say('Waiting for game state')
        if #ctx.events('game:state') > 0 then return true end
      end},
    h.ask('appearance', 'Does the scene look correct?', 60),
  }
end
```

A custom step has `name`, optional `description`, `timeout`, `enter(ctx)`, `poll(ctx)`, `onTimeout(ctx)` and `fatal`. Only a literal `true` advances the step; other truthy values do not. Poll returns true to advance, `"abort"` to stop, or nil to continue. A timeout, in seconds, fails the step, calls `onTimeout`, and stops if fatal. A `timeout` that is not a finite number fails the step at once. Errors in `enter` or `poll` fail the step and also stop the run if the step is fatal. An unanswered question is skipped when its timeout expires. An ask without a timeout waits until answered or the run is stopped.

The context offers `pass(name, detail)`, `fail(name, detail)`, `skip(name, detail)`, `check(name, ok, detail)`, `note(text)`, `say(text)`, `send(event, payload)`, `listen(event, fn)`, `events(event)`, `toast(text, ttl)`, `elapsed()`, `t` and shared `state`. `say(text)` updates the live status line and writes a NOTE without changing counts, but only when the text differs from the current line, so it is safe to call from `poll` on every frame. The line clears at the next step. Events contain `at` and `data`; listeners are removed when the run ends. String event payloads that decode to tables are decoded before delivery.

A suite may set `steps.cleanup = function(ctx) ... end` on its returned step list. The runner calls it once when the run ends, before removing listeners and reporting the summary. An error in cleanup is reported as a failure named `suite cleanup`. Cleanup cannot start another run: `arcadePlaytest.run` is ignored while it runs.

The app reads the status the runner sends as `ArcadePlaytestStatus`: `suite`, `step`, `index`, `total`, `description`, `say`, `timeout`, `remaining`, `counts`, `last`, `reason`, `reasonLine`, `question` and `running`. A helper step gets a description by setting the field on the step it returns, for example `local s = h.wait('settle', 2); s.description = 'Let the scene settle'`.

An external caller may answer a question with `arcadePlaytest.answer(result, note, index)`. The optional index must match the current step; omit it to retain the original behavior.

Checks that need more than one player run through the conductor: see [multi-client playtests](../../docs/multi-client-playtests.md).
