# The CLAYOS Walkthrough Book

*A learner's record of building CLAYOS, a Debian-based family and home-server system,
written by Claude, the supervisor, for the project owner.*

Times in this book are **Palestine time** (Asia/Hebron) unless a log line says otherwise.
Started 2026-10-22.

---

## Who this book is for

You are an intensivist nurse who is learning Linux from scratch. You know a great deal about
monitoring complex systems, catching early warning signs, and never trusting a single reading.
That is, quite exactly, how this project is run. So the book uses that lens wherever it helps:

> **ICU lens.** A gate in this project is like a monitor alarm: useless if it can never sound.
> That is why every check is tested by deliberately "making the patient sick" (a *mutation*)
> and confirming that the alarm really goes off.

Every chapter is in English. Key concepts also get a short **Arabic explanation (شرح بالعربية)**,
so that each idea is truly understood, not just read.

## How to read it

| Folder | What is inside | Read it when |
|---|---|---|
| [00-how-we-work/](00-how-we-work/) | The workflow: who does what (me, opencode, Cline), the loop of brief → work → gate → review → push, and the safety rules | **First.** Everything else makes sense after this. |
| [01-milestones/](01-milestones/) | One chapter per milestone (C0, C1, C2, L1, L2…): the goal, the story, the exact commands and output, what went wrong, and how it was caught | In order, like a course |
| [02-concepts/](02-concepts/) | Concept boxes, one Linux idea per file, each with an Arabic explanation | Whenever a chapter links to one |
| [03-exercises/](03-exercises/) | Safe try-it-yourself exercises (in a container or VM), with answers at the bottom | After each milestone chapter |
| [04-incidents/](04-incidents/) | Things that went wrong outside the code: the SSD disconnects, hung containers, two QEMUs at once… and what we learned | Any time; they are short stories |
| [glossary.md](glossary.md) | Every Linux term used, English ↔ Arabic | Keep it open beside you |
| [timeline.md](timeline.md) | What happened when, in Palestine time | To find your place |

## Where the copies are

- **Private (full):** the supervisor's machine. Everything, including agent mistakes and raw logs.
- **Public:** `docs/walkthrough/` in the clayos repository on GitHub, a cleaned copy (no local paths,
  no personal details), updated at each milestone push.

## A promise about honesty

This book records what really happened, including my own mistakes and the workers' mistakes.
A learning record that only shows the successes teaches the wrong lesson.
