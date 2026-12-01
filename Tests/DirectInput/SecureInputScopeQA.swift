import Foundation

private func require(_ condition: Bool, _ message: String) {
    if !condition { fputs("Secure input scope QA failed: \(message)\n", stderr); exit(1) }
}

@main private struct SecureInputScopeQA {
    static func main() {
        let front: pid_t = 100, background: pid_t = 200
        require(SecureInputScope.applies(owner: .regularApp(front), frontmost: front),
                "A secure field in the frontmost app did not keep secure input")
        require(!SecureInputScope.applies(owner: .regularApp(background), frontmost: front),
                "A secure field left in a background app still blocked the frontmost app")
        require(SecureInputScope.applies(owner: .other(background), frontmost: front),
                "A helper or loginwindow secure field was ignored")
        require(SecureInputScope.applies(owner: .unknown, frontmost: front),
                "An unknown secure input owner was ignored")
        require(SecureInputScope.applies(owner: .regularApp(background), frontmost: nil),
                "An unknown frontmost app was treated as outside secure input")
        require(SecureInputScope.applies(owner: .regularApp(background), frontmost: front, focused: background),
                "A focused panel's secure field in a non-frontmost app was ignored")
        require(!SecureInputScope.applies(owner: .regularApp(background), frontmost: front, focused: front),
                "Typing in the frontmost app was blocked by a background app's secure field")
        print("PASS secure input applies only to the frontmost app or unknown/helper owners (pure decision; no keys or text)")
    }
}
