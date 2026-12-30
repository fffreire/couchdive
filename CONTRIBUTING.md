# Contributing

1. Fork the repo and make a branch. One fix or feature per pull request.
2. Run `bin/test`. If you changed the app itself, run `./install.sh` and try it.
3. Open a pull request that says what changed, why, and how you tested it.

@fffreire reviews and merges every pull request.

Rebuilding makes macOS forget the permissions, so you'll have to turn them on again. Set `COUCHDIVE_SIGN_ID` to an Apple Development certificate to avoid that.

Two things won't be merged: ways around the approval, password or CAPTCHA rules, and code copied from projects whose license doesn't allow it.
