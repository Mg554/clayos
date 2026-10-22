# 4. Safety rules: protecting your server while we build

This laptop is your 24/7 home server: your own services (photos, files and more)
all run on it. The project must never harm them. These rules are enforced by scripts, not
just written down.

| Rule | Why | How it is enforced |
|---|---|---|
| Never touch your Docker containers | They are your live services | `watch.sh` compares the container list against a saved baseline every 5 seconds and wakes me if anything changes; the project may only create throw-away containers named `clayos-*` with `--rm` |
| No `sudo` / root on the host | A build mistake as root can break the whole server | `sudo`, `doas` and `pkexec` are replaced for the workers by "shims" that refuse; the watcher also trips on any of them |
| One virtual machine at a time | Two QEMUs at 3 GB each starve your services of memory | A pidfile rule in the gates, plus a watcher tripwire on 2+ QEMUs |
| Every probe container has a time limit inside it | A hung test container wastes memory for hours | Written in the briefs; I stop the ones that hang (this happened twice, see [04-incidents/](../04-incidents/)) |
| Never force-push; scan for secrets before every push | Published history and leaked secrets cannot be taken back | I run the scan myself; the push is always a fast-forward |
| CLAY is frozen | It is your finished v0.3.0 | Nothing writes to `/mnt/WD/testproject`; even deleting its build leftovers needed your explicit yes |
| Stop processes by exact PID, never by a broad name match | `pkill -f qemu` could kill something else | Stop scripts walk the exact process tree |

### شرح بالعربية
**قواعد السلامة:** هذا الحاسوب خادمك المنزلي الذي يعمل طوال الوقت (خدماتك الخاصة)، لذلك لا يُسمح
للعمّال بلمس حاوياتك، ولا باستخدام صلاحيات الجذر root، ولا بتشغيل أكثر من جهاز افتراضي واحد في الوقت نفسه.
وهذه القواعد تُفرَض ببرامج مراقبة تنبّهني فورًا، لا بالثقة وحدها. مثل بروتوكولات السلامة في العناية المركزة:
مكتوبة، ومُراقَبة، ولا تعتمد على الذاكرة.
