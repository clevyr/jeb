// jeb-sim: the connector simulator (docs/design/connectors.md, 3.0 and section 5, chunk 2).
//   jeb-sim serve --scenario <name> [--seed N] [--scenarios <dir>] [--lifetime-ms N]
//   jeb-sim serve --live [--seed N] [--lifetime-ms N]
//   jeb-sim job <name>          (runs the scenario job-<name> beside the binary; a background job, 3.14)
//   jeb-sim setup | forget      (append the argument to argv.log in JEB_CONNECTOR_DATA)
// All behaviour is in the other files; this one only reads the command line.

import Foundation

func simFail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

guard let options = SimOptions.parse(Array(CommandLine.arguments.dropFirst())) else {
    simFail("usage: jeb-sim serve --scenario <name> [--seed N] [--scenarios <dir>] [--lifetime-ms N] | serve --live [--seed N] [--lifetime-ms N] | setup | forget", 2)
}

let dataEnv = ProcessInfo.processInfo.environment["JEB_CONNECTOR_DATA"]
let dataDir = (dataEnv?.isEmpty ?? true) ? nil : dataEnv

switch options.mode {
case .setup, .forget:
    let io = SimIO(dataDir: dataDir)
    io.append("argv.log", Array((CommandLine.arguments.dropFirst().joined(separator: " ") + "\n").utf8))
    exit(0)
case .live:
    let scenario = SimScenario(name: "live", seed: options.seed ?? 1)
    SimRunner(scenario: scenario, options: options, isLive: true, io: SimIO(dataDir: nil)).run()
case .job(let name):
    // a job is a scenario named job-<name>, found beside the binary; a stdout that the host reads on the same wire as serve
    let dir = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("scenarios").path ?? "scenarios"
    do {
        let scenario = try SimScenario.load(name: "job-" + name, dir: dir)
        SimRunner(scenario: scenario, options: options, isLive: false, io: SimIO(dataDir: dataDir)).run()
    } catch {
        simFail("jeb-sim: cannot load job: \(error)", 2)
    }
case .scenario(let name):
    let dir = options.scenariosDir ?? (Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("scenarios").path ?? "scenarios")
    do {
        let scenario = try SimScenario.load(name: name, dir: dir)
        SimRunner(scenario: scenario, options: options, isLive: false, io: SimIO(dataDir: dataDir)).run()
    } catch {
        simFail("jeb-sim: cannot load scenario: \(error)", 2)
    }
}
