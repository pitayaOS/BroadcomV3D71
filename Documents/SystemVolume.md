# The second copy of the plug-in, on the system's volume

For whoever installs the driver. The driver works without this copy, except for 3D in web pages.

## In short

3D in Safari (WebGL, WebGL 2, WebGPU) needs a second copy of the Metal plug-in in the folder where Apple's own graphics drivers are. If it is missing,
macOS uses the first copy, and only 3D in web pages is missing.

| | First copy | Second copy |
|---|---|---|
| Place | `/Library/GPUBundles/BroadcomV3D71MTLDriver.bundle` | `/System/Library/Extensions/BroadcomV3D71MTLSystem.bundle` |
| Volume | Data | System, which macOS mounts read-only |
| Needed for | The desktop and all programs, if there is no second copy | 3D in Safari and in other programs that show web pages with WebKit |
| Owner and mode | `root:wheel` | `root:wheel`, folders and programs 755, other files 644 |
| After an update of macOS | Stays | Expected to be gone, see below |

The two have the same content. **Only the name of the folder differs, and it must differ**: Metal looks in `/Library/GPUBundles` first and takes what
has the name it looks for. With one name for both, the second copy would never be used.

## Why the first copy is not enough

Safari does not draw 3D itself. A process of WebKit does, `com.apple.WebKit.GPU`, and Apple's sandbox rules for it are strict. They let it load program
code only from a few system folders. `/System/Library/Extensions` is one of them, `/Library/GPUBundles` is not. The system's log then has a line of the
sandbox with `deny` and `file-map-executable` for the first copy, WebKit has no Metal device, and the page gets no WebGL and no WebGPU. The desktop and
most programs have wider rules and are not concerned.

## What this does not do

The copy changes none of Apple's rules and switches no protection off. It is put in a place that the rules allow for graphics drivers. It is one folder; no file
of Apple's is changed or replaced. But the system's volume has to be one that can be written to, which it is not on a Mac as sold: see "Putting it there".

## Which of the two is used

The kernel extension tells Metal which name to look for (`MetalPluginName`). It starts with the first copy's name. Once the system's volume is mounted it
looks whether the second copy is there, and only then says the second name. To see it on a running system:

```sh
ioreg -l -w0 -rc BroadcomV3D71Accelerator | grep MetalPluginName
sudo lsof -c WindowServer | grep BroadcomV3D71
```

The first line says which name the kernel extension gave, the second which file the window server has loaded. With the second copy, the kernel's log also
has the line `BroadcomV3D71: Metal's plug-in is the one on the system's volume`.

**Both copies must be of one build.** The kernel extension does not compare them: an old second copy is used before a new first one. Whoever replaces one
replaces both, or takes the second away first.

## Putting it there

macOS has to start from the system's volume itself and not from a sealed snapshot: `mount` then shows `/dev/diskNsM on /` with no `@` and no `sealed`. The
system's protection also has to let its volume be mounted for writing. Both were so on the systems tried. On a Mac as sold neither is so, and these steps are not for one.

**A. From another Mac**, with the disk attached and its System volume mounted for writing at `$V` (tried on a disk image):

```sh
ditto BroadcomV3D71MTLDriver.bundle "$V/System/Library/Extensions/BroadcomV3D71MTLSystem.bundle"
sync; diskutil unmount "$V"
```

If that volume is mounted without owners, the files belong to nobody. That was enough in QEMU; `root:wheel` is better.

**B. On the running macOS**, as root (tried in QEMU and on a Pi):

```sh
mount -uw /
ditto /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
chown -R root:wheel /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
chmod -R u=rwX,go=rX /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
sync
```

Then restart: the kernel extension looks only once, at the start. **Until that restart the system's volume stays writable.** `mount -ur /` does not make it
read-only again; it ends with "volume could not be mounted: Invalid argument". So do nothing else in between. After the restart, `mount | head -1` should say
`read-only` again.

To see that both copies are the same, before the restart; the two sums must be alike:

```sh
for b in /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle; do
    (cd $b && find . -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256); done
```

## Taking it away again

As root:

```sh
mount -uw /
rm -rf /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
sync
```

Then restart at once; the first copy is used again. Until the restart, programs that start look for a name that is gone.

## Updates of macOS

An update replaces the system's volume, so the second copy should be gone afterwards, while `/Library` stays. **No update has been tried.** The kernel
extension then finds no second copy and keeps the first name: the desktop should come up, and 3D in web pages is missing until the copy is put back.

## What has been tried

With macOS 26.5. On the Pi with an earlier build of the driver than this one.

| | |
|---|---|
| Metal and the window server take the plug-in from `/System/Library/Extensions`, with none in `/Library/GPUBundles` | In QEMU |
| The kernel extension chooses between the two names | In QEMU and on a Pi |
| Safari draws a page with WebGL, one with WebGL 2, and one with WebGPU that also computes | On a Pi (V3D 7.1.10), and the pixels read back are right |
| Programs that were compiled in WebKit's process are kept for the next start | In QEMU, and under macOS 26.5's rules on a Mac (`tools/webkit-rules.sh`) |
| Putting it there by way B, and the restart after it | In QEMU and on a Pi |
| Taking it away, and the restart after it | In QEMU and on a Pi |
| An update of macOS | **Not tried** |
