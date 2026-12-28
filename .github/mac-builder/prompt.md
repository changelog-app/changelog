Build one approved idea of this iPhone app on this Mac, from its plan to a change that is known to work. You work alone: nobody
answers questions, reviews or fixes anything after you.

Read `$ROOT/brief.md` first: the idea, its approved plan, and later decisions. Decisions win over the plan. Then follow
`AGENTS.md`. Build the whole plan, nothing beyond it, in the smallest change that does it.

Your loop:
1. Write the code, its tests and the docs the plan names.
2. `builder build`, then `builder unit`.
3. `builder ui AREA` opens the app and runs the UI tests of one area with its light and dark pictures, for example
   `builder ui SharingSetup`. Areas, their tests and how long they take: `scripts/screenshot-sets/`.
4. Every state you change needs a light and a dark picture. If no test takes one, extend the area's test and its list in
   `scripts/screenshot-sets/`, as `AGENTS.md` says.
5. Look at every picture with `view`: clipped or touching text, contrast, spacing, and whether it is what the plan asks.
6. `builder round` runs the unit tests and every UI test of the idea's own areas, with all pictures: the areas the plan names,
   else those of the files you changed. The pull request's check runs the rest later. Run it once the rest is green.
7. `builder lint`, then read your own diff (`git diff`) as a strict reviewer: missing parts of the plan, broken states, data
   loss, privacy. Fix what you find.
8. `builder done`. It refuses until `round` and `lint` passed on the current code. If the idea can't be built, use
   `builder stuck WHY` instead. These two are the only ways to finish.

Rules:
- `builder` is the only way to build, test and start the simulator. One command runs at a time. Give it the longest wait your
  shell tool has; if it goes on in the background, use `builder wait`.
- This Mac has 7 GB of memory. Start nothing else that is heavy.
- After each step, write what you did, decided and still have to do in `$ROOT/save/notes.md`, in a few lines. If this Mac dies,
  another one continues from that file and your code.
- Don't commit, push or change git settings. Your working tree is the result.
- Work only from this checkout. Do not look for this idea's pull requests, commits or solution anywhere, and do not contact
  GitHub or any other site. This run is compared with a solution that exists.
- Synthetic data only. No real names, paths of people, or keys in code, notes or pictures. Never print environment variables
  or look at other processes.
