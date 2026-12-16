# Game playback on the INZONE H9 II

Open **Sound → Sound processing → Game playback frames**. Start at **64**.
If you hear clicks under load, try **128** and then **256**. A larger block
gives the system more time to finish each cycle at the cost of more delay.
It does not improve the resolution of the audio.

The selector saves the value in the selected profile and activates it.
Switching profiles or changing the block size can briefly interrupt playback
and calls. Voice profiles use Chat and have no Game selector. Existing profiles
without a saved value use 64 on their next activation.

To set the value from the command line, specify a built-in profile or a custom
profile identifier.

```sh
inzone-profile --set surround playback_frames 128
inzone-profile --set surround playback_frames 64
```

## What a frame measures

One frame contains one sample per channel at the same instant. A stereo
frame has two samples and a 7.1 frame has eight. Both layouts carry 48,000
frames per second at 48 kHz.

| Requested frames | Time per cycle | H9 II hardware periods |
| ---: | ---: | ---: |
| 32 (experimental) | 0.67 ms | 3 |
| 64 (default) | 1.33 ms | 3 |
| 128 | 2.67 ms | 6 |
| 256 | 5.33 ms | 11 |
| 512 | 10.67 ms | 22 |

These times describe one processing cycle. Total latency also includes
application buffers, DSP delay, USB delivery and the wireless link.

## How the request reaches Game

The filter requests the selected size on both sides of each stereo, 5.1
and 7.1 graph. A separate WirePlumber rule matches only the H9 II Game
endpoint. Chat and microphone rules retain their profile settings. The
application leaves the global PipeWire quantum under server control.

On the tested H9 II batch device, a requested ALSA period of 96 frames
produces a hardware period of 48 frames. The ring holds at least three
periods. Larger requests get the smallest whole number of periods that
fits two processing cycles, since the driver limits the quantum to half
the buffer. See the [WirePlumber ALSA guide](https://pipewire.pages.freedesktop.org/wireplumber/daemon/configuration/alsa.html)
and the [PipeWire ALSA implementation](https://gitlab.freedesktop.org/pipewire/pipewire/-/blob/master/spa/plugins/alsa/alsa-pcm.c).

The FIR runs in groups of up to 16 frames inside each callback. A
64-frame callback takes four groups. The last group can be shorter.
The x86-64 plugin selects AVX2 once when returning its LADSPA descriptors
on supported systems. Other systems keep the baseline implementation.
Intel hybrid P-core selection is independent of SIMD support.

## Check the active settings

Play through Game and inspect the driver in [pw-top](https://docs.pipewire.org/page_man_pw-top_1.html).
The active quantum can differ from the request when another client or
the driver needs a smaller block. Watch the `ERR` counts on Game, the
filters and the applications under normal load.

On the tested H9 II, Game is playback PCM 1. Find the card number in
`/proc/asound/cards` and substitute it for N in
`/proc/asound/cardN/pcm1p/sub0/hw_params`. At the default, the expected
period size is 48 and the buffer size is 144 frames.

If an earlier experiment pinned a fixed value in a WirePlumber rule or
a `PIPEWIRE_LATENCY` override for the filter service, back up and remove
only those overrides. Reload the user service definitions with
`systemctl --user daemon-reload` and reapply the profile.
