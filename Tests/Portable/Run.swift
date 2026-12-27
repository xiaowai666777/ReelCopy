import Foundation

@main
struct Run {
    static func main() async {
        do { try await MediaChecks.run() }
        catch { print("FAILED \(error)"); exit(1) }
    }
}
