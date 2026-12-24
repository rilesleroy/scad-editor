# ZCAD

Robot CAD you talk to. Type or say what you want, and ZCAD edits one model that holds the solids, the joints, the
materials, the circuit boards and the circuits.

![A robot arm in the 3D view](docs/images/model.webp)

| Explore the model as a graph | See the circuit board as it will be built |
|---|---|
| ![The model graph](docs/images/ast.webp) | ![A circuit board](docs/images/board.webp) |

It is written in [Odin](https://odin-lang.org) and draws with WebGPU. One code base makes the Linux, macOS, Windows,
iPhone and browser versions.

## Run it

You need git, a C compiler and Python 3. A Mac also needs the Xcode command line tools and CMake. The first script
downloads a pinned Odin compiler, wgpu and SDL, and checks each download against a recorded checksum.

```bash
scripts/fetch_deps.sh host
```

```bash
scripts/build.sh
```

This makes `build/ZCAD.app` on a Mac, `build/zcad.exe` on Windows and `build/zcad` on Linux.

| Version | Fetch | Build |
|---|---|---|
| Browser, into `dist` | `scripts/fetch_deps.sh compiler` | `scripts/build_web.sh` |
| iPhone simulator | `scripts/fetch_deps.sh ios` | `scripts/build_ios.sh simulator` |
| iPhone | `scripts/fetch_deps.sh ios` | `scripts/build_ios.sh device` |

Installing on an iPhone needs your own Apple signing. Set `ZCAD_PROFILE` to a provisioning profile and `ZCAD_IDENTITY`
to a signing identity.

## Talk to it

- "Add a 60x40x5 plate and drill a 6mm hole through it"
- "Round the edges by 1 mm"
- "Move it 10 mm left"
- "How heavy is it?"

A small model inside the app matches each request to a tool and works out its values, with no network. If you add a
TypeSafe key in settings, Jev helps with requests the app is unsure about. If you add an OpenAI or Anthropic key, larger
designs go to that service. Keys are kept on your device and sent only to the
service they belong to.

The same tools are available to other programs through an MCP server, built with the Odin compiler that the first script
puts in `build/deps/odin`:

```bash
odin build cmd/mcp -collection:z=src -o:speed -out:build/zcad-mcp
```

## Projects and models

A project is one `.zcad` file with the model, the chat, the camera and the finished meshes. The model is also a small
language, which you can read and export as text:

```
param wall(2.4, min=1, max=6, step=0.1)

part case(mat=pla_black) {
  subtract {
    box([80, 40, 20], r=3)
    box([80 - 2*wall, 40 - 2*wall, 20], at=[0, 0, wall])
  }
}

check light(mass(case) < 60)
```

[docs/DESIGN.md](docs/DESIGN.md) describes the language and every package. [docs/UI.md](docs/UI.md) covers the interface.

## Speed

Shapes are signed distance fields, built only near their surfaces. After an edit, only the changed region is rebuilt.
These are middle times from `cmd/bench_sdf` on a 4 core cloud machine, against the TypeScript kernel this replaced.

| Model | Old | From nothing, 1 thread | From nothing, 4 threads | After an edit, 1 thread |
|---|---|---|---|---|
| Rounded enclosure, 14 cuts, 1 mm cells | 12 ms | 7.3 ms, 1.6x | 3.4 ms, 3.5x | 0.39 ms, 31x |
| Union of 64 spheres, 0.84 mm cells | 858 ms | 20.8 ms, 41x | 9.2 ms, 93x | 3.9 ms, 218x |
| Plate with 256 holes, 1 mm cells | 589 ms | 13.8 ms, 43x | 5.0 ms, 117x | 1.1 ms, 524x |

Smaller cells take longer: the enclosure at 0.5 mm takes 24 ms from nothing on one thread, slower than the old kernel.

![Flame graph of the app at work](docs/images/flame.svg)

## Test

```bash
scripts/test.sh
```

```bash
scripts/test_web.sh
```

`tests/e2e/run.sh` plays scripted sessions through the real app. `scripts/gates.sh` checks the source rules. Every push
is built and tested on Linux, macOS, Windows, a browser and an iPhone simulator.

## Known limits

- Drawing at 60 frames a second has not been measured on a real graphics card or phone.
- A thin fin on a solid body can be missing from the picture. The app shows a note when that can happen.
- The automatic router uses only the top and bottom copper layers, and slots cannot be drilled.
- Chips act as open or resistive loads in circuit simulation.
- Closing a browser tab right after an edit can lose that edit.
- Dictation has not been tried with a real microphone.
