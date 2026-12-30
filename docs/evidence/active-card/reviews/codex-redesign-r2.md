- **P2 — PWA motion remains untested.** [pwa-redesign-shots.mjs:221](/Users/richie/code/quickr-worktrees/fix-active-card/docs/evidence/active-card/scripts/pwa-redesign-shots.mjs:221) captures transition frames but does not assert intermediate widths or reduced-motion behavior. The new browser checks address the final geometry portion of finding 5, but not its motion portion.

The hour-size change addresses the reported `1:02:03` clipping case, though its unit test checks the class rather than rendered fit. The iOS accessibility-size branch now explicitly stacks the time block.

I accept the dispute on finding 3: the supplied frame sequence is evidence of intermediate and overshooting widths, so my claim that the custom layout could not animate without animatable weights was incorrect.

The iOS summary and overlay changes appear consistent with the intended structure, but I cannot verify overlay hit testing, VoiceOver traversal, or large-text header behavior from the diff alone. Those still need device or simulator accessibility testing; I would not treat the VoiceOver fix as fully verified yet.