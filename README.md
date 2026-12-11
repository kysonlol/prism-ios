# prism-ios

An iOS "external" for Roblox for jailed devices.

i decided to make this open sourced because no one really uses it and maintaining software that no one uses is useless. 

This wont be maintained

# Key system

This still has a key system intact that I couldnt be bothered to remove myself

If you still want me to make some money, you can keep it on.

You can also just, remove it, or use this key thats gonna expire in 2029. 

`prismios`

# Features

- **Aimbot & ESP:** Drawing via metal. Highlight (fake) chams, generic external esp things, generic external aimbot things like wallcheck, triggerbot and more. Nothing special
- **Local Player:** Anti fling, noclip, walkspeed, jumppower, gravity.
- **Server Explorer:** Live server explorer and you can join any server thats not full (uses URL scheme, roblox://). It also has game functions like region, join bigger server, smaller server, etc
- **Datamodel Explorer:** Look at datamodel, very cool. Also you can r/w some properties

Theres some more stuff i forgot

# usage

if you ever decide you want to use this, you will require a mac. it is technically possible to do it on jailbroken devices but requires more work.

first, get the version of decrypted roblox (decrypt.day or decrypt urself) and then install it via PlayCover

then, run the dumper inside `/dumper/`

then change the offsets.h inside `/offsets/` to that

then, build again. once builded, you get a .dylib and a .bundle. you can use the patch.py and point it to Roblox binary inside Roblox.ipa/Payload/Roblox.app/Roblox (so just rewrite the path). it automatically does it for you

**i highly advise using patch.py rather than just injecting the dylib yourself. you also have to write specific keys in info.plist. just use the script, unless u want to do everything manually**

then thats your new patched ipa. export it and install it however u want

some offsets may be incorrect because the dumper is ass. its most likely FOV or size. i recommend using frida to cross check

# launcher

if you used it before, prism ios uses a launcher, forked from geode. the reason why we used it was because it was easier to push out live updates (since you had to provide a codesigning certificate, the launcher can automatically fetch latest builds with almost no user interaction and sign the builds themselves) and deeper customization

however, the launcher required developer certs with get-task-allow, which only so much people had. in short, you do not need a launcher for this

# is this detected by roblox

not sure

# Future of Prism iOS

If you couldnt tell, its over

However, i am working on something bigger in the meantime. Unrelated to Prism

# Credits

[nyxolz](https://github.com/nyxolz) - for just being nyxolz

[upio](https://github.com/upio) - stupid dumper

claude, chatgpt and deepseek - for help

Join the [Discord](https://discord.gg/prismmacos).

Its not my discord, but its Prism's discord.

# Yop if you're reading this, I hate you
