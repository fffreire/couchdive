<p align="center"><img src="assets/logo.png" width="140" alt="A mouse pointer landing on a couch"></p>

<h1 align="center">Couchdive</h1>

<p align="center">Skydivers jump out of planes. You stay on the couch and talk to your Mac.</p>

Say what you want, and Couchdive does it with your mouse and keyboard. It talks back only when it matters: the answer you asked for, something it needs from you, or a problem.

It's a small native Swift app, inspired by OpenAI's Skydive and the many open source versions of it. It isn't affiliated with OpenAI or Anthropic.

## Try it

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/fffreire/couchdive.git
cd couchdive
./install.sh
```

Turn on the permissions it lists. A small bar appears and stays on screen. While it shows a waveform, just talk:

- "Open Calculator and work out 18% of 240"
- "What does this error mean?"
- "Reply to Ana that I'll be there at eight"

Click the waveform to turn listening off or on, or press **Space and C at the same time**, or say "stop listening". You can pick other keys in Settings. You can add to a request while it's working, and drag the bar anywhere. Drop it on the left or right side of the screen and it turns into a narrow vertical strip.

It thinks with Claude: either your [Claude Code](https://claude.com/claude-code) login or an Anthropic API key, which is kept in your Keychain.

## It speaks

Most of these agents answer on screen. Couchdive answers out loud, in the language you used, and listens for your reply when it asks something. Everything else, such as "Opening Mail" or "Sent", is only shown on the bar. Talk over it or press Esc to cut it off.

The voices that come with macOS are basic. Better free ones are in System Settings → Accessibility → Spoken Content → System voice → Manage Voices, and Couchdive picks the best one you have.

## It moves like a person

<img src="assets/motion.svg" alt="Fourteen curved pointer paths ending at different spots on a button, with 150 click points spread over it">

Lines are pointer paths, dots are clicks. Every path is a different curve that speeds up, slows down and sometimes overshoots. Clicks land anywhere on the button except dead centre, after a pause that is never the same twice. That makes it easy to follow with your eyes, and easy to stop in time.

The model follows [Emulating Human-Like Mouse Movement Using Bezier Curves and Behavioural Models](https://ijirt.org/publishedpaper/IJIRT183343_PAPER.pdf) (Adarsh S, Venkateshan and Suresh, 2025).

It isn't made for getting past bot checks, and it hands CAPTCHAs over to you.

## You stay in charge

- You choose how often it asks before doing something, in Settings. Say yes or no, or click. Silence means no.
  - **Low**: never. Not even for payments, so only pick this if you're watching.
  - **Medium** (the default): it does what you ask, including sending and deleting. It asks first for payments, ads and GitHub pull requests, and when something risky wasn't your idea.
  - **High**: once, right before the step that counts, such as Send. Opening the chat and typing need no yes.
- It has its own orange pointer and works in its own app, so you can keep using your Mac. A few things still need your pointer: it waits until you're not using it, borrows it for a moment and puts it back.
- Esc or saying "stop" stops what it's doing. Talk over it and it goes quiet.
- It pauses while another app uses the microphone, so nobody on a call can give it orders (macOS 14.2 or later). Click "Listen anyway" on the bar if you want it on during a call.
- It never types into password fields.
- To notice two plain keys like Space and C, it has to look at key presses. It doesn't save or send them. With a shortcut like ⌃⌥Space, macOS does the watching instead.
- Your voice is turned into text on your Mac. That text goes to Claude, with a screenshot of the display you're using at each step. While it keeps listening, this includes anything it hears nearby, such as a video or someone else talking. It ignores what isn't meant for it, but Claude still sees it.

It can still get things wrong, so keep an eye on it.

## Contributing

Ideas and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md). MIT license.
