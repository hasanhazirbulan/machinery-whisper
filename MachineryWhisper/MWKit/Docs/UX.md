# Design notes

Use the MWMark, MWInk, MWPaper, MWCoral, MWMuted, MWTrack, and MWSurface assets, with SwiftUI’s system font, Dynamic Type, and VoiceOver.

| Role | Color |
|---|---|
| Background | `#FFFAF0` |
| Text and measurement dial | `#241E1C` |
| Secondary text | `#68605B` |
| Actions and progress | `#FF7544` |

- Use dark text on orange. Orange never means a fault.
- Before a measurement, show the profile’s real name, speed, phone position, and reference count. If the references are not complete, offer to take the next one.
- During a measurement, the ring shows elapsed time and the text shows time left. The mark stays still, and the live dBFS level has its own label.
- Save nothing when a measurement is cancelled. If the signal is not good enough, explain why and offer another try.
- Show only computed values in results. Do not hard-code sample text or durations.
