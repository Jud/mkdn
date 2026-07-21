# Autobahn demo

This small workspace exercises mkdn's native Autobahn board with realistic,
rich card content.

Open `BACKLOG.md` in mkdn. Its Autobahn schema is enough for mkdn to recognize
the backlog and open directly into Board mode; no server is required.

To also exercise the optional connection indicator, point an Autobahn server at
this directory:

```sh
node server.mjs /path/to/mkdn/fixtures/autobahn-demo
```

The demo config uses port 4780. mkdn reports the running server but never starts
or manages it.
