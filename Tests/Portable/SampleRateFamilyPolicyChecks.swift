@main
struct SampleRateFamilyPolicyChecks {
    static func main() {
        for (source, two, four) in [(44_100.0, 88_200.0, 176_400.0),
                                     (48_000, 96_000, 192_000),
                                     (88_200, 88_200, 88_200),
                                     (96_000, 96_000, 96_000),
                                     (176_400, 176_400, 176_400), (192_000, 192_000, 192_000)] {
            precondition(SampleRateFamilyPolicy.target(sourceRate: source, factor: 1) == source)
            precondition(SampleRateFamilyPolicy.target(sourceRate: source, factor: 2) == two)
            precondition(SampleRateFamilyPolicy.target(sourceRate: source, factor: 4) == four)
            precondition(SampleRateFamilyPolicy.canUseFixed96(source))
        }
        for rate in [22_050.0, 32_000, 48_001, 384_000] {
            precondition(SampleRateFamilyPolicy.target(sourceRate: rate) == rate)
            precondition(!SampleRateFamilyPolicy.canUseFixed96(rate))
        }
        for rate in [-1.0, 0, .nan, .infinity] {
            precondition(SampleRateFamilyPolicy.target(sourceRate: rate) == 96_000)
            precondition(!SampleRateFamilyPolicy.canUseFixed96(rate))
        }
        for factor in [Int.min, -1, 0, 3, Int.max] {
            precondition(SampleRateFamilyPolicy.target(sourceRate: 44_100, factor: factor) == 44_100)
        }
        print("PASS 44.1/48/88.2/96 kHz sample-rate family and fixed-96 eligibility")
    }
}
