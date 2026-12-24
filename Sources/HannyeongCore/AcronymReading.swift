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
        mbc mbti mcp mcu md mdx mfa mhz mb mkv ml mlb mle mlops mlp mmorpg mms mpeg mpg mq mqtt mri mrr msa msg msi mtls mtu mtv mvc \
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
        """.split(separator: " ").map(String.init))

    /// Chat shorthand people type as bare jamo. An acronym that begins with it (`ssd`: ㄴㄴ, then ㅇ)
    /// waits for the end of the word, so ㄴㄴ이거 does not turn into English on the way.
    static let chatShorthand: Set<String> = [
        "ㅇㅇ", "ㄱㄱ", "ㅋㅋ", "ㅎㅎ", "ㅠㅠ", "ㅜㅜ", "ㅡㅡ", "ㄴㄴ", "ㄷㄷ", "ㄹㄹ", "ㅂㅂ", "ㅅㅅ", "ㅈㅈ", "ㅊㅊ",
        "ㄹㅇ", "ㅇㅋ", "ㅈㅅ", "ㄳ", "ㅅㄱ", "ㅊㅋ", "ㅎㅇ", "ㅇㅈ", "ㄱㅊ", "ㄱㄷ", "ㅇㄷ", "ㅈㄴ", "ㅄ", "ㅅㅍ", "ㄹㅈ", "ㅅㅇ",
    ]

    /// Endings beyond the particles that follow a registered name.
    private static let endings = RegisteredEntityReading.particlesAndConnectors.union([
        "입니다", "인데", "이라", "라", "이라고", "라고", "이라는", "라는", "이란", "란", "이야", "야", "이면", "면", "이요", "요", "용",
        "들", "에는", "에게서", "으로는", "로는", "과는", "와는", "하고", "하는", "하면", "해", "해서", "했", "할", "한", "합니다",
    ])
    private static let endingStarts = Set(endings.flatMap { ending in
        let keys = LayoutConversion.keys(for: ending)
        return (1..<keys.count).map { String(keys.prefix($0)) }
    })

    /// The English reading of a known acronym, alone or before a Korean ending, when `predicted` lost it to
    /// stray jamo. Nil keeps the prediction. `isComplete` is false while the word is still being typed.
    static func candidate(raw: String, predicted: String, candidates: [Candidate], isComplete: Bool) -> Candidate? {
        guard predicted != raw,
              let korean = candidates.first(where: { $0.splitIndex == nil && $0.text != raw })?.text,
              korean.contains(where: isJamo) else { return nil }
        let keys = raw.lowercased()
        if acronyms.contains(keys) {
            guard isComplete || !startsWithChatShorthand(korean) else { return nil }
            return candidates.first { $0.text == raw }
        }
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

    /// How many keys the acronym that begins `raw` has, or 0.
    public static func length(in raw: String, candidates: [Candidate]) -> Int {
        guard let korean = candidates.first(where: { $0.splitIndex == nil && $0.text != raw })?.text,
              let acronym = candidate(raw: raw, predicted: korean, candidates: candidates, isComplete: true)
                ?? candidate(raw: raw, predicted: korean, candidates: candidates, isComplete: false) else { return 0 }
        return acronym.splitIndex ?? raw.count
    }

    private static func startsWithChatShorthand(_ korean: String) -> Bool {
        chatShorthand.contains { korean.hasPrefix($0) }
    }

    private static func isJamo(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3131...0x3163).contains($0.value) }
    }
}
