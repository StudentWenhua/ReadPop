import Foundation

enum AppLanguage: String, Codable, Equatable, CaseIterable, Sendable {
    case en = "en"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja = "ja"
    case ko = "ko"
    case es = "es"
    case fr = "fr"
    case de = "de"

    /// Native display name (autonym) shown in the Language submenu so users can always find their own language.
    var nativeName: String {
        switch self {
        case .en: return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .es: return "Español"
        case .fr: return "Français"
        case .de: return "Deutsch"
        }
    }
}

/// Unified, language-neutral voice presets for edge-tts (consistent across all UI languages).
let curatedEdgeVoices: [VoiceOption] = [
    VoiceOption(id: "en-US-EmmaMultilingualNeural", displayTitle: "Emma (EN)"),
    VoiceOption(id: "en-US-AndrewMultilingualNeural", displayTitle: "Andrew (EN)"),
    VoiceOption(id: "zh-CN-YunxiNeural", displayTitle: "Yunxi (ZH)"),
    VoiceOption(id: "zh-CN-YunjianNeural", displayTitle: "Yunjian (ZH)"),
    VoiceOption(id: "zh-CN-XiaoxiaoNeural", displayTitle: "Xiaoxiao (ZH)"),
    VoiceOption(id: "zh-CN-YunyangNeural", displayTitle: "Yunyang (ZH)"),
    VoiceOption(id: "zh-TW-HsiaoChenNeural", displayTitle: "HsiaoChen (ZH-TW)"),
    VoiceOption(id: "ja-JP-NanamiNeural", displayTitle: "Nanami (JA)"),
    VoiceOption(id: "ko-KR-SunHiNeural", displayTitle: "SunHi (KO)"),
    VoiceOption(id: "es-ES-ElviraNeural", displayTitle: "Elvira (ES)"),
    VoiceOption(id: "fr-FR-YvetteNeural", displayTitle: "Yvette (FR)"),
    VoiceOption(id: "de-DE-TanjaNeural", displayTitle: "Tanja (DE)"),
]

struct L10n: Sendable {
    let language: AppLanguage

    init(language: AppLanguage) {
        self.language = language
    }

    init(preference: String, preferredLanguages: [String] = Locale.preferredLanguages) {
        self.language = Self.resolve(preference: preference, preferredLanguages: preferredLanguages)
    }

    static func resolve(
        preference: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        let normalized = preference
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if normalized.isEmpty || normalized == "auto" {
            for candidate in preferredLanguages {
                if let matched = matchLocaleTag(candidate) {
                    return matched
                }
            }
            return .en
        }

        if let matched = matchLocaleTag(normalized) {
            return matched
        }

        for candidate in preferredLanguages {
            if let matched = matchLocaleTag(candidate) {
                return matched
            }
        }
        return .en
    }

    private static func matchLocaleTag(_ rawTag: String) -> AppLanguage? {
        let tag = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")

        if tag == "zh-hant" || tag.hasPrefix("zh-hant-")
            || tag == "zh-tw" || tag == "zh-hk" || tag == "zh-mo" {
            return .zhHant
        }
        if tag == "zh" || tag == "zh-hans" || tag.hasPrefix("zh-hans-")
            || tag == "zh-cn" || tag == "zh-sg" || tag.hasPrefix("zh-") {
            return .zhHans
        }
        if tag == "en" || tag.hasPrefix("en-") { return .en }
        if tag == "ja" || tag.hasPrefix("ja-") { return .ja }
        if tag == "ko" || tag.hasPrefix("ko-") { return .ko }
        if tag == "es" || tag.hasPrefix("es-") { return .es }
        if tag == "fr" || tag.hasPrefix("fr-") { return .fr }
        if tag == "de" || tag.hasPrefix("de-") { return .de }
        return nil
    }

    // MARK: - Status Texts

    var buffering: String {
        switch language {
        case .en: return "Synthesizing"
        case .zhHans: return "合成中"
        case .zhHant: return "合成中"
        case .ja: return "合成中"
        case .ko: return "합성 중"
        case .es: return "Sintetizando"
        case .fr: return "Synthèse"
        case .de: return "Synthese"
        }
    }

    var paused: String {
        switch language {
        case .en: return "Paused"
        case .zhHans: return "已暂停"
        case .zhHant: return "已暫停"
        case .ja: return "一時停止"
        case .ko: return "일시정지"
        case .es: return "En pausa"
        case .fr: return "En pause"
        case .de: return "Pausiert"
        }
    }

    func finished(count: Int) -> String {
        switch language {
        case .en: return "Done · \(count) \(count == 1 ? "sentence" : "sentences")"
        case .zhHans: return "已读完 · \(count) 句"
        case .zhHant: return "已讀完 · \(count) 句"
        case .ja: return "完了 · \(count) 文"
        case .ko: return "완료 · \(count)문장"
        case .es: return "Listo · \(count) \(count == 1 ? "frase" : "frases")"
        case .fr: return "Terminé · \(count) \(count == 1 ? "phrase" : "phrases")"
        case .de: return "Fertig · \(count) \(count == 1 ? "Satz" : "Sätze")"
        }
    }

    private static func formatCount(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    func wordCount(_ count: Int) -> String {
        let n = Self.formatCount(count)
        switch language {
        case .en: return "\(n) \(count == 1 ? "word" : "words")"
        case .zhHans: return "\(n) 字"
        case .zhHant: return "\(n) 字"
        case .ja: return "\(n) 文字"
        case .ko: return "\(n)자"
        case .es: return "\(n) \(count == 1 ? "palabra" : "palabras")"
        case .fr: return "\(n) \(count == 1 ? "mot" : "mots")"
        case .de: return "\(n) \(count == 1 ? "Wort" : "Wörter")"
        }
    }

    func selectedWordCount(selected: Int, total: Int) -> String {
        let sel = Self.formatCount(selected)
        let tot = Self.formatCount(total)
        switch language {
        case .en: return "\(sel) / \(tot) selected"
        case .zhHans: return "已选 \(sel) / \(tot) 字"
        case .zhHant: return "已選 \(sel) / \(tot) 字"
        case .ja: return "選択 \(sel) / \(tot) 文字"
        case .ko: return "선택 \(sel) / \(tot)자"
        case .es: return "\(sel) / \(tot) sel."
        case .fr: return "\(sel) / \(tot) sél."
        case .de: return "\(sel) / \(tot) gewählt"
        }
    }

    func documentStatsTooltip(words: Int, characters: Int, sentences: Int) -> String {
        let w = wordCount(words)
        let c = Self.formatCount(characters)
        let s = Self.formatCount(sentences)
        switch language {
        case .en: return "\(w) · \(c) chars · \(s) \(sentences == 1 ? "sentence" : "sentences")"
        case .zhHans: return "\(w) · \(c) 字符 · \(s) 句"
        case .zhHant: return "\(w) · \(c) 字元 · \(s) 句"
        case .ja: return "\(w) · \(c) 文字(記号含む) · \(s) 文"
        case .ko: return "\(w) · \(c)자(기호 포함) · \(s)문장"
        case .es: return "\(w) · \(c) car. · \(s) \(sentences == 1 ? "frase" : "frases")"
        case .fr: return "\(w) · \(c) car. · \(s) \(sentences == 1 ? "phrase" : "phrases")"
        case .de: return "\(w) · \(c) Zeichen · \(s) \(sentences == 1 ? "Satz" : "Sätze")"
        }
    }

    var retry: String {
        switch language {
        case .en: return "Retry"
        case .zhHans: return "重试"
        case .zhHant: return "重試"
        case .ja: return "再試行"
        case .ko: return "재시도"
        case .es: return "Reintentar"
        case .fr: return "Réessayer"
        case .de: return "Erneut"
        }
    }

    // MARK: - Tooltips, Menus & Accessibility

    var pinTooltip: String {
        switch language {
        case .en: return "Pin window on top"
        case .zhHans: return "置顶窗口"
        case .zhHant: return "置頂視窗"
        case .ja: return "最前面に固定"
        case .ko: return "항상 위에 고정"
        case .es: return "Fijar ventana"
        case .fr: return "Épingler la fenêtre"
        case .de: return "Fenster anheften"
        }
    }

    var pinnedTooltip: String {
        switch language {
        case .en: return "Pinned on top (click to unpin)"
        case .zhHans: return "已置顶（点击取消置顶）"
        case .zhHant: return "已置頂（點擊取消置頂）"
        case .ja: return "最前面に固定中（クリックで解除）"
        case .ko: return "고정됨 (클릭하여 해제)"
        case .es: return "Fijada (clic para desfijar)"
        case .fr: return "Épinglée (cliquer pour détacher)"
        case .de: return "Angeheftet (zum Lösen klicken)"
        }
    }

    var unpinnedTooltip: String {
        switch language {
        case .en: return "Not pinned (click to pin on top)"
        case .zhHans: return "未置顶（点击置顶窗口）"
        case .zhHant: return "未置頂（點擊置頂視窗）"
        case .ja: return "固定解除中（クリックで固定）"
        case .ko: return "고정 안 됨 (클릭하여 고정)"
        case .es: return "Sin fijar (clic para fijar)"
        case .fr: return "Non épinglée (cliquer pour épingler)"
        case .de: return "Nicht angeheftet (zum Anheften klicken)"
        }
    }

    var fontSizeTooltip: String {
        switch language {
        case .en: return "Text size (⌘+ / ⌘-)"
        case .zhHans: return "字号 (⌘+ / ⌘-)"
        case .zhHant: return "字號 (⌘+ / ⌘-)"
        case .ja: return "文字サイズ (⌘+ / ⌘-)"
        case .ko: return "글자 크기 (⌘+ / ⌘-)"
        case .es: return "Tamaño de texto (⌘+ / ⌘-)"
        case .fr: return "Taille du texte (⌘+ / ⌘-)"
        case .de: return "Textgröße (⌘+ / ⌘-)"
        }
    }

    var moreOptionsTooltip: String {
        switch language {
        case .en: return "Text size, language & config"
        case .zhHans: return "字号、语言与配置"
        case .zhHant: return "字號、語言與設定"
        case .ja: return "文字サイズ・言語・設定"
        case .ko: return "글자 크기, 언어 및 설정"
        case .es: return "Tamaño, idioma y configuración"
        case .fr: return "Taille, langue et configuration"
        case .de: return "Textgröße, Sprache & Konfiguration"
        }
    }

    var menuFontSize: String {
        switch language {
        case .en: return "Text Size"
        case .zhHans: return "字号"
        case .zhHant: return "字號"
        case .ja: return "文字サイズ"
        case .ko: return "글자 크기"
        case .es: return "Tamaño de texto"
        case .fr: return "Taille du texte"
        case .de: return "Textgröße"
        }
    }

    var menuLanguage: String {
        switch language {
        case .en: return "Language"
        case .zhHans: return "界面语言"
        case .zhHant: return "介面語言"
        case .ja: return "言語"
        case .ko: return "언어"
        case .es: return "Idioma"
        case .fr: return "Langue"
        case .de: return "Sprache"
        }
    }

    var menuLanguageAuto: String {
        switch language {
        case .en: return "Follow System"
        case .zhHans: return "跟随系统"
        case .zhHant: return "跟隨系統"
        case .ja: return "システムに従う"
        case .ko: return "시스템 설정 따르기"
        case .es: return "Seguir sistema"
        case .fr: return "Suivre le système"
        case .de: return "Systemsprache"
        }
    }

    var menuOpenConfig: String {
        switch language {
        case .en: return "Open Config File…"
        case .zhHans: return "打开配置文件…"
        case .zhHant: return "打開設定檔…"
        case .ja: return "設定ファイルを開く…"
        case .ko: return "설정 파일 열기…"
        case .es: return "Abrir configuración…"
        case .fr: return "Ouvrir la configuration…"
        case .de: return "Konfiguration öffnen…"
        }
    }

    var menuFontLarger: String {
        switch language {
        case .en: return "Larger"
        case .zhHans: return "增大字号"
        case .zhHant: return "增大字號"
        case .ja: return "大きく"
        case .ko: return "크게"
        case .es: return "Más grande"
        case .fr: return "Agrandir"
        case .de: return "Größer"
        }
    }

    var menuFontSmaller: String {
        switch language {
        case .en: return "Smaller"
        case .zhHans: return "减小字号"
        case .zhHant: return "減小字號"
        case .ja: return "小さく"
        case .ko: return "작게"
        case .es: return "Más pequeño"
        case .fr: return "Réduire"
        case .de: return "Kleiner"
        }
    }

    func menuFontSizeLabel(_ pt: Int) -> String {
        guard pt == 16 else { return "\(pt) pt" }
        switch language {
        case .en: return "Default (16 pt)"
        case .zhHans: return "标准 (16 pt)"
        case .zhHant: return "標準 (16 pt)"
        case .ja: return "標準 (16 pt)"
        case .ko: return "기본 (16 pt)"
        case .es: return "Normal (16 pt)"
        case .fr: return "Normal (16 pt)"
        case .de: return "Standard (16 pt)"
        }
    }

    var closeTooltip: String {
        switch language {
        case .en: return "Close & stop (Esc)"
        case .zhHans: return "关闭并停止 (Esc)"
        case .zhHant: return "關閉並停止 (Esc)"
        case .ja: return "閉じて停止 (Esc)"
        case .ko: return "닫기 및 중지 (Esc)"
        case .es: return "Cerrar y detener (Esc)"
        case .fr: return "Fermer et arrêter (Esc)"
        case .de: return "Schließen & stoppen (Esc)"
        }
    }

    var prevSentenceTooltip: String {
        switch language {
        case .en: return "Previous sentence (←)"
        case .zhHans: return "上一句 (←)"
        case .zhHant: return "上一句 (←)"
        case .ja: return "前の文 (←)"
        case .ko: return "이전 문장 (←)"
        case .es: return "Frase anterior (←)"
        case .fr: return "Phrase précédente (←)"
        case .de: return "Vorheriger Satz (←)"
        }
    }

    var nextSentenceTooltip: String {
        switch language {
        case .en: return "Next sentence (→)"
        case .zhHans: return "下一句 (→)"
        case .zhHant: return "下一句 (→)"
        case .ja: return "次の文 (→)"
        case .ko: return "다음 문장 (→)"
        case .es: return "Frase siguiente (→)"
        case .fr: return "Phrase suivante (→)"
        case .de: return "Nächster Satz (→)"
        }
    }

    var playPauseTooltip: String {
        switch language {
        case .en: return "Pause / Resume (Space)"
        case .zhHans: return "暂停 / 继续 (空格)"
        case .zhHant: return "暫停 / 繼續 (空白鍵)"
        case .ja: return "一時停止 / 再開 (Space)"
        case .ko: return "일시정지 / 재생 (Space)"
        case .es: return "Pausar / Reanudar (Espacio)"
        case .fr: return "Pause / Lecture (Espace)"
        case .de: return "Pause / Fortsetzen (Leertaste)"
        }
    }

    var playAccessibility: String {
        switch language {
        case .en: return "Play"
        case .zhHans: return "播放"
        case .zhHant: return "播放"
        case .ja: return "再生"
        case .ko: return "재생"
        case .es: return "Reproducir"
        case .fr: return "Lire"
        case .de: return "Abspielen"
        }
    }

    var pauseAccessibility: String {
        switch language {
        case .en: return "Pause"
        case .zhHans: return "暂停"
        case .zhHant: return "暫停"
        case .ja: return "一時停止"
        case .ko: return "일시정지"
        case .es: return "Pausar"
        case .fr: return "Pause"
        case .de: return "Pausieren"
        }
    }

    var speedTooltip: String {
        switch language {
        case .en: return "Playback speed ([ / ])"
        case .zhHans: return "朗读倍速 ([ / ])"
        case .zhHant: return "朗讀倍速 ([ / ])"
        case .ja: return "再生速度 ([ / ])"
        case .ko: return "재생 속도 ([ / ])"
        case .es: return "Velocidad ([ / ])"
        case .fr: return "Vitesse ([ / ])"
        case .de: return "Geschwindigkeit ([ / ])"
        }
    }

    var voiceTooltip: String {
        switch language {
        case .en: return "Voice"
        case .zhHans: return "音色"
        case .zhHant: return "音色"
        case .ja: return "音声"
        case .ko: return "음성"
        case .es: return "Voz"
        case .fr: return "Voix"
        case .de: return "Stimme"
        }
    }

    var edgeVoiceOptions: [VoiceOption] {
        curatedEdgeVoices
    }

    // MARK: - TTSError Descriptions

    func errorBinaryNotFound(_ path: String) -> String {
        switch language {
        case .en: return "TTS binary not found: \(path)"
        case .zhHans: return "未找到语音引擎: \(path)"
        case .zhHant: return "找不到語音引擎: \(path)"
        case .ja: return "音声エンジンが見つかりません: \(path)"
        case .ko: return "TTS 실행 파일을 찾을 수 없음: \(path)"
        case .es: return "Motor TTS no encontrado: \(path)"
        case .fr: return "Moteur TTS introuvable : \(path)"
        case .de: return "TTS-Programm nicht gefunden: \(path)"
        }
    }

    func errorUnauthorized(statusCode: Int, detail: String) -> String {
        let base: String
        switch language {
        case .en: base = "Unauthorized (HTTP \(statusCode))"
        case .zhHans: base = "认证失败 (HTTP \(statusCode))"
        case .zhHant: base = "驗證失敗 (HTTP \(statusCode))"
        case .ja: base = "認証エラー (HTTP \(statusCode))"
        case .ko: base = "인증 실패 (HTTP \(statusCode))"
        case .es: base = "No autorizado (HTTP \(statusCode))"
        case .fr: base = "Non autorisé (HTTP \(statusCode))"
        case .de: base = "Nicht autorisiert (HTTP \(statusCode))"
        }
        return detail.isEmpty ? base : "\(base): \(detail)"
    }

    func errorRateLimited(detail: String) -> String {
        let base: String
        switch language {
        case .en: base = "Rate limited (HTTP 429)"
        case .zhHans: base = "请求过于频繁 (HTTP 429)"
        case .zhHant: base = "請求過於頻繁 (HTTP 429)"
        case .ja: base = "リクエスト制限 (HTTP 429)"
        case .ko: base = "요청 한도 초과 (HTTP 429)"
        case .es: base = "Límite alcanzado (HTTP 429)"
        case .fr: base = "Limite atteinte (HTTP 429)"
        case .de: base = "Ratenlimit erreicht (HTTP 429)"
        }
        return detail.isEmpty ? base : "\(base): \(detail)"
    }

    func errorHTTP(statusCode: Int, detail: String) -> String {
        let base: String
        switch language {
        case .en: base = "HTTP error \(statusCode)"
        case .zhHans: base = "HTTP 错误 \(statusCode)"
        case .zhHant: base = "HTTP 錯誤 \(statusCode)"
        case .ja: base = "HTTP エラー \(statusCode)"
        case .ko: base = "HTTP 오류 \(statusCode)"
        case .es: base = "Error HTTP \(statusCode)"
        case .fr: base = "Erreur HTTP \(statusCode)"
        case .de: base = "HTTP-Fehler \(statusCode)"
        }
        return detail.isEmpty ? base : "\(base): \(detail)"
    }

    func errorNetwork(_ detail: String) -> String {
        switch language {
        case .en: return "Network error: \(detail)"
        case .zhHans: return "网络错误: \(detail)"
        case .zhHant: return "網路錯誤: \(detail)"
        case .ja: return "ネットワークエラー: \(detail)"
        case .ko: return "네트워크 오류: \(detail)"
        case .es: return "Error de red: \(detail)"
        case .fr: return "Erreur réseau : \(detail)"
        case .de: return "Netzwerkfehler: \(detail)"
        }
    }

    func errorInvalidURL(_ raw: String) -> String {
        switch language {
        case .en: return "Invalid API URL: \(raw)"
        case .zhHans: return "无效的 API 地址: \(raw)"
        case .zhHant: return "無效的 API 網址: \(raw)"
        case .ja: return "無効な API URL: \(raw)"
        case .ko: return "잘못된 API URL: \(raw)"
        case .es: return "URL de API inválida: \(raw)"
        case .fr: return "URL d'API invalide : \(raw)"
        case .de: return "Ungültige API-URL: \(raw)"
        }
    }

    func errorInvalidConfig(_ detail: String) -> String {
        switch language {
        case .en: return "Invalid provider config: \(detail)"
        case .zhHans: return "无效的引擎配置: \(detail)"
        case .zhHant: return "無效的引擎設定: \(detail)"
        case .ja: return "無効なプロバイダ設定: \(detail)"
        case .ko: return "잘못된 공급자 설정: \(detail)"
        case .es: return "Configuración inválida: \(detail)"
        case .fr: return "Configuration invalide : \(detail)"
        case .de: return "Ungültige Konfiguration: \(detail)"
        }
    }

    func errorCommandFailed(code: Int32, detail: String) -> String {
        switch language {
        case .en: return detail.isEmpty ? "Synthesis failed (exit \(code))" : "Synthesis failed: \(detail)"
        case .zhHans: return detail.isEmpty ? "语音合成失败 (错误码 \(code))" : "语音合成失败: \(detail)"
        case .zhHant: return detail.isEmpty ? "語音合成失敗 (錯誤碼 \(code))" : "語音合成失敗: \(detail)"
        case .ja: return detail.isEmpty ? "音声合成に失敗 (終了コード \(code))" : "音声合成に失敗: \(detail)"
        case .ko: return detail.isEmpty ? "음성 합성 실패 (코드 \(code))" : "음성 합성 실패: \(detail)"
        case .es: return detail.isEmpty ? "Error de síntesis (código \(code))" : "Error de síntesis: \(detail)"
        case .fr: return detail.isEmpty ? "Échec de synthèse (code \(code))" : "Échec de synthèse : \(detail)"
        case .de: return detail.isEmpty ? "Synthese fehlgeschlagen (Code \(code))" : "Synthese fehlgeschlagen: \(detail)"
        }
    }

    func errorTimeout(_ seconds: Double) -> String {
        let secs = Int(round(seconds))
        switch language {
        case .en: return "Synthesis timed out (\(secs)s)"
        case .zhHans: return "语音合成超时 (\(secs)秒)"
        case .zhHant: return "語音合成逾時 (\(secs)秒)"
        case .ja: return "音声合成がタイムアウトしました (\(secs)秒)"
        case .ko: return "음성 합성 시간 초과 (\(secs)초)"
        case .es: return "Tiempo de espera agotado (\(secs)s)"
        case .fr: return "Délai dépassé (\(secs)s)"
        case .de: return "Zeitüberschreitung (\(secs)s)"
        }
    }

    var errorEmptyAudio: String {
        switch language {
        case .en: return "No audio generated"
        case .zhHans: return "未生成有效音频"
        case .zhHant: return "未產生有效音訊"
        case .ja: return "音声が生成されませんでした"
        case .ko: return "생성된 오디오가 없음"
        case .es: return "No se generó audio"
        case .fr: return "Aucun audio généré"
        case .de: return "Kein Audio erzeugt"
        }
    }

    var errorCancelled: String {
        switch language {
        case .en: return "Cancelled"
        case .zhHans: return "已取消"
        case .zhHant: return "已取消"
        case .ja: return "キャンセル"
        case .ko: return "취소됨"
        case .es: return "Cancelado"
        case .fr: return "Annulé"
        case .de: return "Abgebrochen"
        }
    }

    func errorPlaybackFailed(_ detail: String) -> String {
        switch language {
        case .en: return "Audio playback failed: \(detail)"
        case .zhHans: return "音频播放失败: \(detail)"
        case .zhHant: return "音訊播放失敗: \(detail)"
        case .ja: return "再生に失敗しました: \(detail)"
        case .ko: return "오디오 재생 실패: \(detail)"
        case .es: return "Error de reproducción: \(detail)"
        case .fr: return "Échec de lecture : \(detail)"
        case .de: return "Wiedergabefehler: \(detail)"
        }
    }

    // MARK: - Library & Chapters

    var libraryTitle: String {
        switch language {
        case .en: return "Library"
        case .zhHans: return "资料库"
        case .zhHant: return "資料庫"
        case .ja: return "ライブラリ"
        case .ko: return "보관함"
        case .es: return "Biblioteca"
        case .fr: return "Bibliothèque"
        case .de: return "Mediathek"
        }
    }

    var libraryTooltip: String {
        switch language {
        case .en: return "Library"
        case .zhHans: return "资料库"
        case .zhHant: return "資料庫"
        case .ja: return "ライブラリ"
        case .ko: return "보관함"
        case .es: return "Biblioteca"
        case .fr: return "Bibliothèque"
        case .de: return "Mediathek"
        }
    }

    var backToReaderTooltip: String {
        switch language {
        case .en: return "Back to Reader"
        case .zhHans: return "返回朗读页"
        case .zhHant: return "返回朗讀頁"
        case .ja: return "リーダーに戻る"
        case .ko: return "읽기 화면으로"
        case .es: return "Volver al lector"
        case .fr: return "Retour au lecteur"
        case .de: return "Zurück zum Reader"
        }
    }

    var saveToLibraryTooltip: String {
        switch language {
        case .en: return "Add to Library"
        case .zhHans: return "加入资料库"
        case .zhHant: return "加入資料庫"
        case .ja: return "ライブラリに追加"
        case .ko: return "보관함에 추가"
        case .es: return "Añadir a la biblioteca"
        case .fr: return "Ajouter à la bibliothèque"
        case .de: return "Zur Mediathek hinzufügen"
        }
    }

    var savedInLibraryTooltip: String {
        switch language {
        case .en: return "In Library — click to remove"
        case .zhHans: return "已在资料库中（点击移出）"
        case .zhHant: return "已在資料庫中（點擊移出）"
        case .ja: return "ライブラリに保存済み（クリックで削除）"
        case .ko: return "보관함에 저장됨 (클릭하여 제거)"
        case .es: return "En la biblioteca (clic para quitar)"
        case .fr: return "Dans la bibliothèque (cliquer pour retirer)"
        case .de: return "In der Mediathek (zum Entfernen klicken)"
        }
    }

    var librarySearchPlaceholder: String {
        switch language {
        case .en: return "Search library..."
        case .zhHans: return "搜索资料库…"
        case .zhHant: return "搜尋資料庫…"
        case .ja: return "ライブラリを検索…"
        case .ko: return "보관함 검색…"
        case .es: return "Buscar en la biblioteca…"
        case .fr: return "Rechercher dans la bibliothèque…"
        case .de: return "Mediathek durchsuchen…"
        }
    }

    var libraryEmptyTitle: String {
        switch language {
        case .en: return "Your Library is Empty"
        case .zhHans: return "资料库还是空的"
        case .zhHant: return "資料庫還是空的"
        case .ja: return "ライブラリは空です"
        case .ko: return "보관함이 비어 있습니다"
        case .es: return "Tu biblioteca está vacía"
        case .fr: return "Votre bibliothèque est vide"
        case .de: return "Deine Mediathek ist leer"
        }
    }

    var libraryEmptySubtitle: String {
        switch language {
        case .en: return "Click the bookmark icon while reading to save, or drop an EPUB, Markdown, or text file here."
        case .zhHans: return "朗读时点击右上角书签即可加入资料库，或直接拖入 EPUB / Markdown / 文本文件。"
        case .zhHant: return "朗讀時點擊右上角書籤即可加入資料庫，或直接拖入 EPUB / Markdown / 純文字檔。"
        case .ja: return "再生中に右上のブックマークで保存するか、EPUB・Markdown・テキストファイルをドラッグできます。"
        case .ko: return "읽는 중 우측 상단 북마크로 저장하거나 EPUB, Markdown, 텍스트 파일을 끌어다 놓으세요."
        case .es: return "Pulsa el marcador mientras lees para guardar, o arrastra aquí un archivo EPUB, Markdown o de texto."
        case .fr: return "Cliquez sur le signet en cours de lecture pour enregistrer, ou déposez un fichier EPUB, Markdown ou texte."
        case .de: return "Klicke beim Lesen auf das Lesezeichen oder ziehe eine EPUB-, Markdown- oder Textdatei hierher."
        }
    }

    var tocSearchPlaceholder: String {
        switch language {
        case .en: return "Search chapters..."
        case .zhHans: return "搜索章节…"
        case .zhHant: return "搜尋章節…"
        case .ja: return "章を検索…"
        case .ko: return "목차 검색…"
        case .es: return "Buscar capítulos…"
        case .fr: return "Rechercher un chapitre…"
        case .de: return "Kapitel durchsuchen…"
        }
    }

    func chapterNumber(_ index: Int) -> String {
        switch language {
        case .en: return "Section \(index)"
        case .zhHans: return "第 \(index) 节"
        case .zhHant: return "第 \(index) 節"
        case .ja: return "第\(index)節"
        case .ko: return "\(index)절"
        case .es: return "Sección \(index)"
        case .fr: return "Section \(index)"
        case .de: return "Abschnitt \(index)"
        }
    }

    var menuContinueReading: String {
        switch language {
        case .en: return "Continue Reading"
        case .zhHans: return "继续朗读"
        case .zhHant: return "繼續朗讀"
        case .ja: return "続きを読む"
        case .ko: return "계속 읽기"
        case .es: return "Seguir leyendo"
        case .fr: return "Continuer la lecture"
        case .de: return "Weiterlesen"
        }
    }

    var menuRemoveFromLibrary: String {
        switch language {
        case .en: return "Remove from Library"
        case .zhHans: return "从资料库移出"
        case .zhHant: return "從資料庫移出"
        case .ja: return "ライブラリから削除"
        case .ko: return "보관함에서 제거"
        case .es: return "Quitar de la biblioteca"
        case .fr: return "Retirer de la bibliothèque"
        case .de: return "Aus Mediathek entfernen"
        }
    }

    var tocTooltip: String {
        switch language {
        case .en: return "Table of Contents"
        case .zhHans: return "章节目录"
        case .zhHant: return "章節目錄"
        case .ja: return "目次"
        case .ko: return "목차"
        case .es: return "Índice"
        case .fr: return "Table des matières"
        case .de: return "Inhaltsverzeichnis"
        }
    }

    var prevChapterTooltip: String {
        switch language {
        case .en: return "Previous Chapter"
        case .zhHans: return "上一章"
        case .zhHant: return "上一章"
        case .ja: return "前の章"
        case .ko: return "이전 장"
        case .es: return "Capítulo anterior"
        case .fr: return "Chapitre précédent"
        case .de: return "Vorheriges Kapitel"
        }
    }

    var nextChapterTooltip: String {
        switch language {
        case .en: return "Next Chapter"
        case .zhHans: return "下一章"
        case .zhHant: return "下一章"
        case .ja: return "次の章"
        case .ko: return "다음 장"
        case .es: return "Capítulo siguiente"
        case .fr: return "Chapitre suivant"
        case .de: return "Nächstes Kapitel"
        }
    }

    func confirmRemoveLibraryTitle(_ title: String) -> String {
        switch language {
        case .en: return "Remove \"\(title)\" from Library?"
        case .zhHans: return "从资料库移除「\(title)」？"
        case .zhHant: return "從資料庫移除「\(title)」？"
        case .ja: return "「\(title)」をライブラリから削除しますか？"
        case .ko: return "\"\(title)\" 항목을 라이브러리에서 삭제할까요?"
        case .es: return "¿Eliminar \"\(title)\" de la biblioteca?"
        case .fr: return "Retirer « \(title) » de la bibliothèque ?"
        case .de: return "„\(title)“ aus der Bibliothek entfernen?"
        }
    }

    var confirmRemoveLibraryMessage: String {
        switch language {
        case .en: return "Its saved copy and reading progress in ReadPop will be permanently deleted."
        case .zhHans: return "ReadPop 中保存的副本和阅读进度将被永久移除。"
        case .zhHant: return "ReadPop 中儲存的副本與閱讀進度將被永久移除。"
        case .ja: return "ReadPop に保存されたコピーと読書位置が完全に削除されます。"
        case .ko: return "ReadPop에 저장된 사본과 읽기 위치가 영구적으로 삭제됩니다."
        case .es: return "La copia guardada y el progreso de lectura en ReadPop se eliminarán de forma permanente."
        case .fr: return "La copie enregistrée et la progression dans ReadPop seront définitivement supprimées."
        case .de: return "Die gespeicherte Kopie und der Lesefortschritt in ReadPop werden dauerhaft gelöscht."
        }
    }

    var confirmRemoveButton: String {
        switch language {
        case .en: return "Remove"
        case .zhHans: return "移除"
        case .zhHant: return "移除"
        case .ja: return "削除"
        case .ko: return "삭제"
        case .es: return "Eliminar"
        case .fr: return "Retirer"
        case .de: return "Entfernen"
        }
    }

    var cancelButton: String {
        switch language {
        case .en: return "Cancel"
        case .zhHans: return "取消"
        case .zhHant: return "取消"
        case .ja: return "キャンセル"
        case .ko: return "취소"
        case .es: return "Cancelar"
        case .fr: return "Annuler"
        case .de: return "Abbrechen"
        }
    }

    var errorManagedCopyFailed: String {
        switch language {
        case .en: return "Could not save a local copy to the Library. Check disk space or file permissions."
        case .zhHans: return "无法将文件保存到资料库，请检查磁盘空间或文件权限。"
        case .zhHant: return "無法將檔案儲存至資料庫，請檢查磁碟空間或檔案權限。"
        case .ja: return "ライブラリにコピーを保存できませんでした。ディスク容量または権限を確認してください。"
        case .ko: return "라이브러리에 사본을 저장할 수 없습니다. 디스크 공간이나 파일 권한을 확인하세요."
        case .es: return "No se pudo guardar una copia en la biblioteca. Comprueba el espacio en disco o los permisos."
        case .fr: return "Impossible d'enregistrer une copie dans la bibliothèque. Vérifiez l'espace disque ou les autorisations."
        case .de: return "Lokale Kopie konnte nicht in der Bibliothek gespeichert werden. Prüfe Speicherplatz oder Zugriffsrechte."
        }
    }

    func localizedLoadError(_ error: Error) -> String {
        if let loadErr = error as? DocumentLoadError {
            switch loadErr {
            case .fileInTrash(let name):
                switch language {
                case .en: return "\"\(name)\" is in the Trash. Put it back before opening."
                case .zhHans: return "「\(name)」位于废纸篓中，请先放回原处再打开。"
                case .zhHant: return "「\(name)」位於垃圾桶中，請先放回原處再開啟。"
                case .ja: return "「\(name)」はゴミ箱にあります。元に戻してから開いてください。"
                case .ko: return "\"\(name)\" 파일이 휴지통에 있습니다. 원래 위치로 복원한 뒤 여세요."
                case .es: return "\"\(name)\" está en la Papelera. Devuélvelo a su ubicación antes de abrirlo."
                case .fr: return "« \(name) » est dans la Corbeille. Remettez-le à sa place avant de l'ouvrir."
                case .de: return "„\(name)“ befindet sich im Papierkorb. Lege die Datei vor dem Öffnen zurück."
                }
            case .permissionDenied(let name):
                switch language {
                case .en: return "Cannot read \"\(name)\" due to missing file permissions."
                case .zhHans: return "没有权限读取「\(name)」，请检查文件位置或权限。"
                case .zhHant: return "沒有權限讀取「\(name)」，請檢查檔案位置或權限。"
                case .ja: return "「\(name)」を読み取る権限がありません。ファイルの場所や権限を確認してください。"
                case .ko: return "\"\(name)\" 파일을 읽을 권한이 없습니다. 위치와 권한을 확인하세요."
                case .es: return "No hay permisos para leer \"\(name)\"."
                case .fr: return "Autorisation refusée pour lire « \(name) »."
                case .de: return "Keine Berechtigung zum Lesen von „\(name)“."
                }
            case .fileNotFound(let name):
                switch language {
                case .en: return "Could not find \"\(name)\"."
                case .zhHans: return "找不到文件「\(name)」。"
                case .zhHant: return "找不到檔案「\(name)」。"
                case .ja: return "「\(name)」が見つかりませんでした。"
                case .ko: return "\"\(name)\" 파일을 찾을 수 없습니다."
                case .es: return "No se encontró \"\(name)\"."
                case .fr: return "Fichier introuvable : « \(name) »."
                case .de: return "„\(name)“ wurde nicht gefunden."
                }
            case .fileTooLarge(let name, let mb):
                switch language {
                case .en: return "\"\(name)\" exceeds the \(mb) MB plain-text limit."
                case .zhHans: return "「\(name)」超过了纯文本 \(mb) MB 的上限。"
                case .zhHant: return "「\(name)」超過了純文字 \(mb) MB 的上限。"
                case .ja: return "「\(name)」はプレーンテキストの上限（\(mb) MB）を超えています。"
                case .ko: return "\"\(name)\" 파일이 일반 텍스트 제한(\(mb) MB)을 초과합니다."
                case .es: return "\"\(name)\" supera el límite de \(mb) MB para texto plano."
                case .fr: return "« \(name) » dépasse la limite de \(mb) Mo pour le texte brut."
                case .de: return "„\(name)“ überschreitet das Textlimit von \(mb) MB."
                }
            case .binaryFileNotSupported(let name):
                switch language {
                case .en: return "\"\(name)\" is not a readable text file."
                case .zhHans: return "「\(name)」不是可读的文本文件。"
                case .zhHant: return "「\(name)」不是可讀的文字檔案。"
                case .ja: return "「\(name)」は読み取り可能なテキストファイルではありません。"
                case .ko: return "\"\(name)\" 파일은 읽을 수 있는 텍스트 형식이 아닙니다."
                case .es: return "\"\(name)\" no es un archivo de texto legible."
                case .fr: return "« \(name) » n'est pas un fichier texte lisible."
                case .de: return "„\(name)“ ist keine lesbare Textdatei."
                }
            case .emptyDocument(let name):
                switch language {
                case .en: return "No readable text found in \"\(name)\"."
                case .zhHans: return "「\(name)」中没有可朗读的文字内容。"
                case .zhHant: return "「\(name)」中沒有可朗讀的文字內容。"
                case .ja: return "「\(name)」に読み上げ可能なテキストがありません。"
                case .ko: return "\"\(name)\"에서 읽을 수 있는 텍스트를 찾을 수 없습니다."
                case .es: return "No se encontró texto legible en \"\(name)\"."
                case .fr: return "Aucun texte lisible trouvé dans « \(name) »."
                case .de: return "Kein lesbarer Text in „\(name)“ gefunden."
                }
            case .unsupportedFileType(let name):
                switch language {
                case .en: return "Unsupported file type: \"\(name)\"."
                case .zhHans: return "暂不支持打开该文件类型：「\(name)」。"
                case .zhHant: return "暫不支援開啟此檔案類型：「\(name)」。"
                case .ja: return "未対応のファイル形式です：「\(name)」"
                case .ko: return "지원하지 않는 파일 형식입니다: \"\(name)\""
                case .es: return "Tipo de archivo no compatible: \"\(name)\"."
                case .fr: return "Type de fichier non pris en charge : « \(name) »."
                case .de: return "Nicht unterstützter Dateityp: „\(name)“."
                }
            }
        }
        return error.localizedDescription
    }

    static func formatProgressPercent(_ progress: Double) -> String {
        guard progress.isFinite else { return "0%" }
        let clamped = max(0.0, min(1.0, progress))
        if clamped <= 0 { return "0%" }
        if clamped >= 1.0 { return "100%" }
        let pct = clamped * 100.0
        if pct < 1.0 {
            return String(format: "%.1f%%", max(0.1, pct))
        }
        return "\(Int(round(pct)))%"
    }

    func libraryItemCount(_ count: Int) -> String {
        switch language {
        case .en: return count == 1 ? "1 item" : "\(count) items"
        case .zhHans: return "\(count) 项"
        case .zhHant: return "\(count) 項"
        case .ja: return "\(count) 件"
        case .ko: return "\(count)개"
        case .es: return count == 1 ? "1 elemento" : "\(count) elementos"
        case .fr: return count == 1 ? "1 élément" : "\(count) éléments"
        case .de: return count == 1 ? "1 Eintrag" : "\(count) Einträge"
        }
    }

    var justNow: String {
        switch language {
        case .en: return "Just now"
        case .zhHans: return "刚刚"
        case .zhHant: return "剛剛"
        case .ja: return "たった今"
        case .ko: return "방금"
        case .es: return "Ahora"
        case .fr: return "À l'instant"
        case .de: return "Gerade eben"
        }
    }

    func relativeTime(from date: Date, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 60 { return justNow }
        let minutes = delta / 60
        if minutes < 60 {
            switch language {
            case .en: return "\(minutes)m ago"
            case .zhHans: return "\(minutes) 分钟前"
            case .zhHant: return "\(minutes) 分鐘前"
            case .ja: return "\(minutes)分前"
            case .ko: return "\(minutes)분 전"
            case .es: return "hace \(minutes) min"
            case .fr: return "il y a \(minutes) min"
            case .de: return "vor \(minutes) Min."
            }
        }
        let hours = minutes / 60
        if hours < 24 {
            switch language {
            case .en: return "\(hours)h ago"
            case .zhHans: return "\(hours) 小时前"
            case .zhHant: return "\(hours) 小時前"
            case .ja: return "\(hours)時間前"
            case .ko: return "\(hours)시간 전"
            case .es: return "hace \(hours) h"
            case .fr: return "il y a \(hours) h"
            case .de: return "vor \(hours) Std."
            }
        }
        let days = hours / 24
        switch language {
        case .en: return "\(days)d ago"
        case .zhHans: return "\(days) 天前"
        case .zhHant: return "\(days) 天前"
        case .ja: return "\(days)日前"
        case .ko: return "\(days)일 전"
        case .es: return "hace \(days) d"
        case .fr: return "il y a \(days) j"
        case .de: return "vor \(days) T."
        }
    }
}
