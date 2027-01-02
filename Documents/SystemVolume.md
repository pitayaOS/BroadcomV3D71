# Safari and the GPU: on a sealed system, and with a second copy of the plug-in

## On a sealed system

There is no copy to make. The bundle for the Pi has a folder `Contents/Resources/Safari.bundle` with one link in it, to `/System/Library/Extensions/AppleParavirtGPUMetalIOGPUFamily.bundle/Contents/Resources/d/Contents`.
[The changed kernel](https://github.com/pitayaOS/xnu) shows the bundle there, read-only, and tells its name only to `com.apple.WebKit.GPU`. It does so while System Integrity Protection protects files and the signature check is on, and if the plug-in's signature is on
the list of trusted programs, every file matches the checksum that the signature has for it, and every file, the folder and the link belong to root, can be changed by nobody else and have the flag `restricted`. All of
them have to be readable for everybody, or Safari cannot load them. In every other case, and with a kernel that does not do this, Safari draws with the processor.

If that process crashes three times within an hour, Safari draws with the processor until the next start. The boot argument `safarigpu=0` switches it off.

Two of Apple's checks are passed by. WebKit's sandbox lets that process load programs from few places, as it works on what web pages send. This adds one bundle to them that is not sealed. And Metal refuses a driver from
the folder that the kernel shows. It is given the link inside the plug-in instead, and does not notice where the driver comes from. **A fault in the driver could let a web page take over the Pi.**

## A second copy, without the seal

For whoever installs the driver on a system whose volume is not sealed, with a kernel that does not do this. Without this copy Safari and other programs that show web pages with WebKit draw them with the processor, and without 3D. Everything else works, and Firefox uses the GPU.

## In short

Safari's pages, and 3D in them (WebGL, WebGL 2, WebGPU), need a second copy of the Metal plug-in in the folder where Apple's own graphics drivers are. If it is missing,
macOS uses the first copy, and WebKit's pages are drawn without the GPU.

| | First copy | Second copy |
|---|---|---|
| Place | `/Library/GPUBundles/BroadcomV3D71MTLDriver.bundle` | `/System/Library/Extensions/BroadcomV3D71MTLSystem.bundle` |
| Volume | Data | System, which macOS mounts read-only |
| Needed for | The desktop and all programs, if there is no second copy | Web pages in Safari and in other programs that use WebKit, and 3D in them |
| Owner and mode | `root:wheel` | `root:wheel`, folders and programs 755, other files 644 |
| After an update of macOS | Stayed when 26.7.5 was installed over itself, see below | Expected to be gone, see below |

The two have the same content. **Only the name of the folder differs, and it must differ**: Metal looks in `/Library/GPUBundles` first and takes what
has the name it looks for. With one name for both, the second copy would never be used.

## Why the first copy is not enough

Safari does not draw 3D itself. A process of WebKit does, `com.apple.WebKit.GPU`, and Apple's sandbox rules for it are strict. They let it load program
code only from a few system folders. `/System/Library/Extensions` is one of them, `/Library/GPUBundles` is not. The system's log then has a line of the
sandbox with `deny` and `file-map-executable` for the first copy, WebKit has no Metal device, and the page gets no WebGL and no WebGPU. The desktop and
most programs have wider rules and are not concerned.

## What this does not do

The copy itself changes none of Apple's rules. It is put in a place that the rules allow for graphics drivers. It is one folder; no file of Apple's is changed or
replaced. But it needs a system whose volume is not sealed and can be mounted for writing, which it is not on a Mac as sold: see "Putting it there". That protection
is off on such a system, and macOS does not notice changed system files. How to set one up is not described here.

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

macOS has to start from the system's volume itself and not from a sealed snapshot: `mount` then shows `/dev/diskNsM on /` with no `@` and no `sealed`. System
Integrity Protection also has to let that volume be mounted for writing. On a Mac `csrutil status` and `csrutil authenticated-root status` show the state of both; whether
they tell the truth with the changed kernel of a Pi is not known, but there way B fails if it is not allowed. On a Mac as sold neither is so, and
these steps are not for one.

**A. From another Mac**, with the disk attached and its System volume mounted for writing at `$V`:

```sh
ditto BroadcomV3D71MTLDriver.bundle "$V/System/Library/Extensions/BroadcomV3D71MTLSystem.bundle"
sync; diskutil unmount "$V"
```

If that volume is mounted without owners, the files belong to nobody. Make them `root:wheel`, as in way B. The copy needs the flag `restricted`, too, as explained there.

**B. On the running macOS**, as root:

```sh
mount -uw /
ditto /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
chown -R root:wheel /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
chmod -R u=rwX,go=rX /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
chflags -R restricted /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
sync
```

The flag `restricted` is for a system whose System Integrity Protection does not let everybody write to its files: macOS loads a graphics driver there only from a folder that is
protected. The copy in `/Library/GPUBundles` needs it, too: `chflags -R restricted /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle`. The flag can be set and taken away only while
that protection is off. Set it on the second copy before you restart: the kernel extension looks only whether that copy is there, and if macOS then does not load it, no program has a GPU.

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
chflags -R norestricted /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
rm -rf /System/Library/Extensions/BroadcomV3D71MTLSystem.bundle
sync
```

Then restart at once; the first copy is used again. Until the restart, programs that start look for a name that is gone.

## Updates of macOS

An update is expected to replace the system's volume, so that the second copy is gone. The first copy in `/Library/GPUBundles` stayed when macOS 26.7.5 was installed over itself. If it is gone after another update, the processor draws the desktop, slowly. Install the
plug-in again after an update, both copies from one build, and restart. With a version of macOS that [Limits.md](Limits.md#macos) does not name it is not known whether the driver works.
