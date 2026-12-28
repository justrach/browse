// swiftc Sources/Browse/{BrowseGuide,GuideIntent}.swift tests/guide-intent/main.swift -o /tmp/guide-intent && /tmp/guide-intent
let cases: [(String, BrowseGuide?)] = [
    ("Check the evidence.", .scout),
    ("Which sources agree?", .scout),
    ("Could you please look up opening hours for the museum?", .scout),
    ("Find furnished rentals in San Francisco.", .scout),
    ("Research the cost of a trip to Big Sur.", .scout),
    ("Compare these totals.", .tally),
    ("Show the difference.", .tally),
    ("Explain the variance.", .tally),
    ("Can we calculate the total?", .tally),
    ("Split $136 between four people.", .tally),
    ("$30 food and $80 rent. What is the total?", .tally),
    ("Big Sur for two: $380 for the hotel, $86 for fuel and $164 for food. Our budget is $700. How much is left, and what does each person pay? Use only these numbers.", .tally),
    ("Draft a reply.", .pip),
    ("Now draft a short reply with those numbers.", .pip),
    ("Please rewrite this email with citations.", .pip),
    ("", nil),
    ("Hi", nil),
    ("Thanks for checking the sources.", nil),
    ("What is a draft?", nil),
    ("I wrote a draft about the budget.", nil),
    ("Do you know Scout, Tally and Pip?", nil),
    ("How did that work?", nil),
    ("Open a new tab", nil),
    ("Search my tabs", nil),
    ("Find the bug in my code", .patch),
    ("Design a website", .muse),
    ("Show the difference between red and blue.", nil),
    ("Draft beer is good.", nil),
    ("Write a landing page in HTML", nil),
    ("Write a Swift function to calculate totals.", .patch),
    ("Write a Python parser.", .patch),
    ("Write tests", .patch),
    ("Edit this photo.", nil),
    ("Draft a plan for a website", nil),
    ("Researcher profile", nil),
    ("Drafting is fun.", nil),
    ("Translate the draft into French.", .echo),
    ("How do I say hello in Malay?", .echo),
    ("Summarize this page in two lines", .sage),
    ("Recap the main takeaways.", .sage),
    ("Plan a weekend in Kyoto", .atlas),
    ("Make a three-day itinerary", .atlas),
    ("Debug this function.", .patch),
    ("Create a dashboard.", .muse),
    ("I like the design", nil),
    ("Tell me about your agents", nil)
]

for (request, expected) in cases {
    let result = BrowseGuide.matching(request)
    precondition(result == expected, "\(request) matched \(String(describing: result))")
}
print("PASS \(cases.count) automatic agent matches")
for guide in BrowseGuide.allCases {
    precondition(BrowseGuide.matching(guide.starter) == guide, "Starter does not match \(guide)")
}
print("PASS every editable starter routes to its own agent")
