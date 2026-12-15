import Foundation

// These checks exercise the rule transformation without starting the browser.
enum Store {
    static var settings: UserDefaults { fatalError("Unexpected access to browser settings") }
}

extension CookieShieldTests {
    private typealias Rule = [String: Any]

    private static func prune(_ rules: [Rule]) throws -> [Rule] {
        let data = try JSONSerialization.data(withJSONObject: rules)
        guard let json = Shield.pruneSlowGlobalCosmetics(data),
              let result = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Rule]
        else { fatalError("Cosmetic rules did not round-trip") }
        return result
    }

    static func checkCosmetics() throws {
        func hide(_ selector: String, trigger: Rule = ["url-filter": ".*"]) -> Rule {
            ["trigger": trigger, "action": ["type": "css-display-none", "selector": selector]]
        }
        let first = hide("#ad-banner-first")
        let second = hide(".ad-banner-second")
        let exception: Rule = [
            "trigger": ["url-filter": ".*", "if-top-url": ["example.org"]],
            "action": ["type": "ignore-previous-rules"],
        ]
        let scoped = hide(".ad", trigger: ["url-filter": ".*", "if-domain": ["example.org"]])
        let input = [
            first, second, exception, first, scoped, second,
            hide(".ad-banner-other", trigger: ["url-filter": "example.org"]),
            hide(".ad-banner-slot.featured"), hide(".123-ad-banner"), first,
        ]
        let result = try prune(input)
        check(result.count == input.count - 1, "Only the first two rules should combine")
        check((result[0]["action"] as? Rule)?["selector"] as? String == "#ad-banner-first,.ad-banner-second",
              "Simple selectors should combine in order")
        let suffix = try input.dropFirst(2).flatMap { try prune([$0]) }
        check((Array(result.dropFirst()) as NSArray) == (suffix as NSArray), "Changed a rule or crossed an exception")

        let file = URL(fileURLWithPath: "Assets/Shield/cosmetic.json.xz")
        let packed = try Data(contentsOf: file)
        let data = try (packed as NSData).decompressed(using: .lzma) as Data
        let rules = try JSONSerialization.jsonObject(with: data) as! [Rule]
        // Interleave a scoped rule to force each rule through the same pruning
        // logic separately. Removing those markers gives the unbatched baseline.
        let marker = hide(".boundary", trigger: ["url-filter": ".*", "if-domain": ["boundary.invalid"]])
        let baseline = try prune(rules.flatMap { [$0, marker] }).filter { ($0 as NSDictionary) != (marker as NSDictionary) }
        let compact = try prune(rules)
        var index = 0
        for rule in compact {
            if (rule as NSDictionary) == (baseline[index] as NSDictionary) {
                index += 1
                continue
            }
            let selector = (rule["action"] as! Rule)["selector"] as! String
            let parts = selector.components(separatedBy: ",")
            check((2...64).contains(parts.count), "Unexpected group size")
            for part in parts {
                let expanded = hide(part, trigger: rule["trigger"] as! Rule)
                check((expanded as NSDictionary) == (baseline[index] as NSDictionary),
                      "Selector, trigger or position changed at \(index)")
                index += 1
            }
        }
        check(index == baseline.count && compact.count < baseline.count, "Lost selectors or failed to batch")
        let before = try JSONSerialization.data(withJSONObject: baseline).count
        let after = try JSONSerialization.data(withJSONObject: compact).count
        print("Cosmetic rules verified in order. \(baseline.count) → \(compact.count) actions, \(before) → \(after) JSON bytes.")
    }
}
