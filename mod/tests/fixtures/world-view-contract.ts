// The exact bytes the desktop app's World writes for the W-V1 case in desktop/tests/world-test.swift, which reads this file
// and asserts its own output equals them. mod/tests/world-view.test.tsx asserts the plugin's reader accepts them. Keep the
// one string literal on one line: the Swift test extracts it. Change it only together with the writer, the reader and the spec.
export const WORLD_VIEW_CONTRACT_AT = 1_780_000_000
export const WORLD_VIEW_CONTRACT =
  '{"v":1,"at":1780000000,"ttl":600,"connectors":{"apple.health":{"via":"host","seen":1779740800,"kinds":{"steps":{"n":4200,"at":1779996400}}},"observe.slack":{"via":"observe","seen":1780000000,"kinds":{"call":{"e":"read","n":7,"at":1780000000},"newer":{"e":"new","at":1779999990},"state":{"e":"connected","at":1780000000},"tie":{"e":"serve","n":2,"at":1779999950},"write":{"n":1,"at":1779999900}}},"quiet":{"via":"observe","seen":1779999000,"kinds":{}}}}\n'
