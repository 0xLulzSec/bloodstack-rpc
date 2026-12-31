# Example

`main.blood` in the package root is the runnable example: it registers
three procedures (`math.add`, `greet`, and the role-guarded
`admin.stats`), dispatches single and batch requests, shows a denied
call, and prints the generated JavaScript and Blood clients.

```sh
cd examples && blood run
```

Expected dispatch output:

```
procedures: math.add, greet, admin.stats
{"ok":true,"result":{"sum":5},"id":1}
{"ok":true,"result":{"message":"Hello, Ana (called by ana)."}}
{"ok":false,"error":{"code":"unauthorized","message":"procedure admin.stats needs a signed-in caller","details":[]}}
{"ok":true,"result":{"uptime_seconds":3600,"mode":"demo"}}
[{"ok":true,"result":{"sum":2}},{"ok":false,"error":{"code":"not_found","message":"no such procedure: nope","details":[]}}]
```
