import Foundation

/// English acronyms whose keys compose to stray jamo, such as `vpn` (페ㅜ) and `ssd` (ㄴㄴㅇ).
/// The model picks that reading when nothing before the word says English.
public enum AcronymReading {
    /// General, publicly known acronyms and file types. Never add words taken from anyone's typing.
    /// Left out, because the keys mean something in Korean too:
    /// - whole syllables (`db` 유, `sms` 는, `cmd` 층) and the start of a Korean word (`tldr` 싱ㄱ)
    /// - chat shorthand (`rt` ㄳ, `tv` ㅅㅍ, `sdr` ㄴㅇㄱ), and two consonants that could be some
    ///   (`cd` ㅊㅇ); of those only `qa`, `qr` and `vr` are here
    static let acronyms = Set("""
        abi acl adb adhd adsl aes agi api apk apm arpu asap ascii asic asmr asr atm avi avif aws \
        bbc bbq bcc bgm bgp bios bmi bmp bmw bom bpm bsd btc bts btw \
        cad cctv cdc cdma cdn ceo cfo cgi cjk cli cmyk cnn coo cpi cpm cpp cpu cqrs crc crm crt crud csa csi csr css csv cta cto ctr \
        ctrl cve cvs cvss cwe \
        dci ddl ddos ddr dkim dll dmarc dom dpi dpo dram drm dsl dslr dsp dto dvd dvi \
        ebpf eda edr eeprom elb eol epub erp esc esg esim esl esm eta etc etf eth etl exe \
        faq fbi fda fomo fsm ftp ftth fyi \
        gan gcc gcp gdb gdp gdpr ggml gguf gmo gnu gpio gpl gpu grpc gsm gtm gtx gui \
        hba hbm hbo hdd hdmi hdr heic hfc hhkb hls hmac hnsw hpa hr hsl hsm hsts hsv html http https hud hvac hz \
        iaas iam ibm icmp icu ide idf idp ieee ietf imap imax imdb imei imf imu iops ios iot ipa ipad ipc ipo ips ipsec iptv ipv \
        irc irs isbn iso isp itx \
        jdk jpa jpeg jpg jre js json jsonl jsp jsx jtag jtbc jvm jwks jwt \
        kbo kbs kcal kfc kgb khz kms knn kpi kpop kvm kyc \
        lan lcd ldap led lfs lg lhc llm lpddr lru lsp lstm lte ltv lvm lxc \
        mbc mcp mcu md mdx mfa mhz mb mkv ml mlb mle mlops mlp mmorpg mms mpeg mpg mq mqtt mri mrr msa msg msi mtls mtu mtv mvc \
        mvp mvvm \
        nas nasa nato nba nbsp nda ndjson ndk nfc nfl nfs nft ngo nhl nhn nlp nlu nosql npc npm nps npu npx nsa nsfw ntfs ntp nvme nyc \
        oauth obd ocr odm oecd oem oidc okr oled omg onnx oop opec orm osi ospf oss osx ota otf otp ott \
        paas pbr pcb pci pcie pcm pct pdf pem pga pgp phd php pid pkg plc png pnpm poc ppi ppl ppm ppo ppt pptx psd psu ptr ptsd pvc \
        pve pvp px pypi \
        qa qr rag ram rce rds rem repo rfc rfid rgb rgba rlhf rnn roi rom rpm rsa rss rsvp rtc rtmp rtos rtp rtsp rtt rtx \
        saas saml sata sbom scp scss sdf sdk sdn seo sft sftp sku slo smb snmp sop spi sql sqs sram src srgb srt ssd sse ssh ssid \
        ssl ssn sso ssr ssrf std stderr stdin stdout stg stl stt svg svm svn sxsw \
        tar tcp tdd tdma tdp tftp tmp toml tpm tpu tsv tsx ttf ttl tts tty tui tvn txt \
        uart uat udid udp ufc ufo uhd ui uk uml unhcr uri url usb usbc usd usdt usr utc utf utm uuid uv uwb ux \
        vad vfx vga vip vlm volte vpn vr vram vsc vtt \
        waf wan wasm wav webp webrtc wep wsl wto wwdc \
        xsl xsrf xss yaml yml ytd zfs zip zsh
        """.split(separator: " ").map(String.init)).union(types)

    /// `mbti` and the personality types whose keys mean nothing in Korean: `infp` is ㅑㅜ레. No English word begins
    /// with these keys either, so any Korean may follow, and the third key already shows English.
    static let types: Set<String> = [
        "mbti", "intj", "intp", "infj", "infp", "istj", "isfj", "estj", "esfj", "istp", "isfp", "estp", "esfp",
    ]
    private static let typeStarts = Set(types.map { String($0.prefix(3)) })
    /// The other four types are Korean words too: 두세 (번), 두서 (없이), (짐을) 두러 and 두레. The model cannot tell
    /// them apart, so each is English only before an ending its Korean word does not take, right after another
    /// type (`namesType`), or before a separator in `stops`, where its Korean word cannot end.
    static let koreanTypes: [String: (endings: Set<String>, stops: String)] = {
        let common: Set<String> = ["야", "인데", "랑", "이랑", "들", "끼리", "한테", "라서", "이라서", "입니다", "이야", "예요", "이에요", "임", "답다"]
        let noun = common.union(["유형", "여자", "남자"])
        // Not 유형, 도, 만, 면, 해, 네 or 요: 두세 유형, 두세 도, 두세 해, 두세네 개, 그냥 두세요.
        return ["entp": (common.union(["는", "가", "의", "처럼", "보다", "라고"]), "?!.,/-"),
                "entj": (noun, "?!.,/-"), "enfj": (noun, "/-"), "enfp": (noun, "/-")]
    }()

    private static let subjects: Set<String> = ["나는", "난", "저는", "너", "너는", "넌", "걔", "걔는", "얘", "얘는", "쟤", "쟤는"]

    /// Endings beyond the particles that follow a registered name.
    private static let endings = RegisteredEntityReading.particlesAndConnectors.union([
        "입니다", "인데", "이라", "라", "이라고", "라고", "이라는", "라는", "이란", "란", "이야", "야", "이면", "면", "이요", "요", "용",
        "들", "에는", "에게서", "으로는", "로는", "과는", "와는", "하고", "하는", "하면", "해", "해서", "했", "할", "한", "합니다",
    ])
    private static let endingStarts = starts(of: endings)
    private static let typeEndings = endings.union(["유형", "여자", "남자", "끼리", "예요", "이에요", "임", "인", "네", "답다", "검사"])
    private static let typeEndingStarts = starts(of: typeEndings)

    private static func starts(of endings: Set<String>) -> Set<String> {
        Set(endings.flatMap { ending in
            let keys = LayoutConversion.keys(for: ending)
            return (1..<keys.count).map { String(keys.prefix($0)) }
        })
    }

    /// The English reading of a known acronym, alone or before a Korean ending, when `predicted` lost it to
    /// stray jamo. Nil keeps the prediction. `separator` is nil while the word is still being typed.
    /// `startsInEnglish` says that right Command made its first letters English.
    static func candidate(raw: String, predicted: String, candidates: [Candidate], before: String = "", separator: String?,
                          startsInEnglish: Bool = false) -> Candidate? {
        guard let korean = candidates.first(where: { $0.splitIndex == nil && $0.text != raw })?.text else { return nil }
        let keys = raw.lowercased(), type = String(keys.prefix(4))
        let reading: Candidate?
        if koreanTypes[type] != nil {
            reading = koreanType(raw: raw, candidates: candidates, before: before, separator: separator, startsInEnglish: startsInEnglish)
        } else if !korean.contains(where: isJamo) {
            return nil
        } else if types.contains(type), raw.count > 4 {
            reading = typeWithTail(raw: raw, predicted: predicted, candidates: candidates, isComplete: separator != nil)
        } else {
            reading = acronym(raw: raw, korean: korean, predicted: predicted, candidates: candidates, isComplete: separator != nil)
        }
        return reading?.text == predicted ? nil : reading
    }

    private static func acronym(raw: String, korean: String, predicted: String, candidates: [Candidate], isComplete: Bool) -> Candidate? {
        guard predicted != raw else { return nil }
        let keys = raw.lowercased()
        // Also on the way to something else: ㄴㄴ이거 passes `ssd` and is Korean again with the next key.
        if acronyms.contains(keys) || (!isComplete && typeStarts.contains(keys)) { return candidates.first { $0.text == raw } }
        // Consonants alone are chat shorthand such as ㄴㄴㅇㅇ, not an acronym with an ending.
        guard raw.count > 2, !korean.allSatisfy(isJamo) else { return nil }
        for split in (2..<raw.count).reversed() where acronyms.contains(String(keys.prefix(split))) {
            guard let mixed = candidates.first(where: { $0.splitIndex == split }) else { continue }
            if endings.contains(String(mixed.text.dropFirst(split)))
                || (!isComplete && endingStarts.contains(String(raw.dropFirst(split)))) {
                return predicted.hasPrefix(raw.prefix(split)) ? nil : mixed
            }
        }
        return nil
    }

    /// The model also reads `infp야` as all English. What it keeps in English needs a known ending.
    private static func typeWithTail(raw: String, predicted: String, candidates: [Candidate], isComplete: Bool) -> Candidate? {
        guard let mixed = candidates.first(where: { $0.splitIndex == 4 }) else { return nil }
        let tail = mixed.text.dropFirst(4)
        let isEnding = typeEndings.contains(String(tail)) || (!isComplete && typeEndingStarts.contains(String(raw.dropFirst(4))))
        let isKorean = !(isComplete ? tail : tail.dropLast()).contains(where: isJamo)
        return isEnding || (isKorean && !predicted.hasPrefix(raw.prefix(4))) ? mixed : nil
    }

    private static func koreanType(raw: String, candidates: [Candidate], before: String, separator: String?, startsInEnglish: Bool) -> Candidate? {
        let type = String(raw.prefix(4)).lowercased(), korean = koreanTypes[type]!
        // `Entp` is 뚜세, which is no word.
        let isCertain = startsInEnglish || raw.first!.isUppercase || namesType(before, anywhere: type == "enfp")
            // 나는 두레 and 나는 두러 say nothing, but 나는 두세 번 and 나는 두서 없이 do.
            || (["enfj", "enfp"].contains(type) && subjects.contains(before.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""))
        guard raw.count > 4 else {
            let stops = separator?.first.map(korean.stops.contains) == true
            return isCertain || stops ? candidates.first { $0.text == raw } : nil
        }
        guard let mixed = candidates.first(where: { $0.splitIndex == 4 }) else { return nil }
        let tail = String(mixed.text.dropFirst(4))
        if isCertain, typeEndings.contains(tail) || (separator == nil && typeEndingStarts.contains(String(raw.dropFirst(4)))) { return mixed }
        // 두세가 may still become 두세가지.
        return korean.endings.contains(tail) && (separator != nil || tail != "가") ? mixed : nil
    }

    /// Whether the text says that a type comes next: `infp랑 `, `INTJ, `, `istj 말고 `, `mbti는 `. Not `infp ` or
    /// `mbti가 `, which 두세 명 and 두세 번 follow as well. `anywhere` takes any mention, for 두레, which has nothing
    /// to do with personality types.
    private static func namesType(_ before: String, anywhere: Bool) -> Bool {
        let names = types.union(koreanTypes.keys).union(["엠비티아이"])
        if anywhere { return names.contains(where: before.lowercased().contains) }
        let text = before.lowercased().split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        let end = text.lastIndex { !" ,/·&:".contains($0) }.map(text.index(after:)) ?? text.startIndex
        var words = text[..<end].split(omittingEmptySubsequences: true) { " ,/(".contains($0) }.map(String.init)
        guard let last = words.last else { return false }
        if names.contains(last) { return text[end...].contains { $0 != " " } }
        if ["말고", "아니면", "하고", "이랑", "또는", "vs"].contains(last) {
            words.removeLast()
            return words.last.map(names.contains) == true
        }
        let joins = ["이랑", "랑", "와", "과", "하고", "이나", "나"]
        return names.contains { name in
            last.hasPrefix(name) && (joins.contains(String(last.dropFirst(name.count)))
                || (["mbti", "엠비티아이"].contains(name) && ["는", "은"].contains(String(last.dropFirst(name.count)))))
        }
    }

    /// How many keys the acronym that begins `raw` has, or 0. Its first letters are known to be English.
    public static func length(in raw: String, candidates: [Candidate]) -> Int {
        guard let korean = candidates.first(where: { $0.splitIndex == nil && $0.text != raw })?.text,
              let acronym = candidate(raw: raw, predicted: korean, candidates: candidates, separator: nil,
                                        startsInEnglish: true) else { return 0 }
        return acronym.splitIndex ?? raw.count
    }

    private static func isJamo(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3131...0x3163).contains($0.value) }
    }
}
