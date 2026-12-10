// SPDX-License-Identifier: GPL-3.0-only
// Native Qt Quick 6 police dispatch subtitle & tactical status overlay for Veyra.
//
// Design contract:
//   * Pure presentation component: accepts only videoRect, caption, status,
//     currentTimeSec, and display options. No ASR, no demo controls, no private
//     Veyra C++ bridge dependencies.
//   * Strictly anchored to `videoRect` (actual displayed video frame inside the
//     player viewport), surviving window resize, fullscreen, and letterbox bars.
//   * Never grabs keyboard focus or intercepts pointer input. Marks visible
//     plates with `videoCover: true` and `passiveVideoCover: true` so Veyra's
//     native D3D12 video-cutout host renders them above the picture without
//     blocking video clicks or playback controls.
//   * Only `status` (confirmed dispatch facts) updates the status indicator;
//     provisional `caption` updates never alter status facts or cause horizontal
//     line jumping.

pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

Item {
    id: root
    objectName: "policeOverlay"
    property real pixelRatio: Screen.devicePixelRatio

    // --- 1. Geometry anchored to actual video content rect -----------------
    // Callers pass the displayed video rect in this item's coordinate space
    // (excluding letterbox/pillarbox bars). Defaults to filling parent.
    property rect videoRect: Qt.rect(0, 0, width, height)
    property real topInset: 0       // Optional extra inset (e.g., pinned TopDock)
    property real bottomInset: 0    // Optional extra inset (e.g., transport bar)
    property bool reducedMotion: false

    // --- 2. Coexistence with Veyra GameSub & native GTA subtitles ----------
    // Matches Veyra's GameSubPosition: "belowOfficial" | "aboveOfficial" | "top" | "none"
    property string gameSubPosition: "belowOfficial"
    property bool gameSubActive: false

    // --- 3. Display preferences --------------------------------------------
    property bool showStatus: true
    property bool showCaption: true
    property string position: "topLeft"     // "topLeft" | "bottomRight"
    readonly property bool bottomRight: position === "bottomRight"
    property bool showSourceText: false     // Optional English original, OFF by default
    property real factExpireSec: 45         // Brightness threshold; backend facts remain intact
    property real statusIdleTimeoutSec: 30 // Entire detail card exits after no fact updates
    property real majorEventDurationSec: 6.5
    property real deploymentDurationSec: 20 // Minimum display lifetime; matching subtitles may extend it.
    property real deploymentCaptionTailSec: 5
    property var deploymentHoldUntil: ({})

    // A long subtitle for this exact audio may outlast the minimum display time.
    // Keep only active unit/timestamp keys; unrelated speech cannot renew them.
    function updateDeploymentHolds() {
        const next = {}, previous = deploymentHoldUntil
        const audioIds = (captionInputs || []).filter(c => c && c.visible !== false && c.provisional !== true)
            .map(c => String(c.audioId || "")).filter(id => id.length > 0)
        for (const item of (status && status.deployments || [])) {
            if (!item || item.updatedAt === undefined) continue
            const key = item.unit + ":" + item.updatedAt
            let until = Math.max(Number(item.updatedAt) + deploymentDurationSec, Number(previous[key] || 0))
            if (audioIds.indexOf(item.assetId) >= 0)
                until = Math.max(until, currentTimeSec + deploymentCaptionTailSec)
            if (until >= currentTimeSec) next[key] = until
        }
        if (JSON.stringify(previous) !== JSON.stringify(next)) deploymentHoldUntil = next
    }
    onStatusChanged: {
        updateDeploymentHolds()
        syncCaptionClock()
        refreshStatusPresentation()
        Qt.callLater(synchronizeSupport)
    }
    onCaptionChanged: { updateDeploymentHolds(); syncCaptionClock() }
    onCaptionsChanged: updateDeploymentHolds()
    onCurrentTimeSecChanged: { updateDeploymentHolds(); refreshStatusPresentation() }

    // --- 4. Simulation / playback clock (seconds) --------------------------
    property real currentTimeSec: 0

    // --- 5. Fingerprint caption input (candidate or confirmed) -----------------
    // Shape:
    //   {
    //     visible: bool,
    //     provisional: bool,
    //     stableText: string,        // confirmed prefix (pinned at left)
    //     provisionalText: string,   // trailing tentative hypothesis
    //     text: string,              // full Chinese text (fallback)
    //     sourceText: string,        // optional English original
    //     speakerRole: string,       // dispatcher/officer; explicit recording metadata
    //     audioId: string,           // confirmed asset; extends its own support status
    //     updatedAt: real
    //   }
    property var caption: null
    // Optional concurrent records; null retains the original single-caption API.
    // Identity belongs to an utterance, never to its dispatcher/officer role.
    property var captions: null
    readonly property var captionInputs: captions !== null ? captions : caption ? [caption] : []
    // A radio line whose audio is already shown as a support row on the board
    // (deployment.assetId === caption.audioId) is not repeated in the feed (v1.1).
    readonly property var boardAssetIds: availableDeploymentItems
        .map(item => item ? String(item.assetId || "") : "").filter(id => id.length > 0)
    readonly property var visibleCaptionInputs: {
        const seen = {}, values = []
        for (const value of captionInputs) {
            if (!captionIsVisible(value)) continue
            const audioId = String(value.audioId || "")
            if (showStatus && audioId.length > 0 && boardAssetIds.indexOf(audioId) >= 0) continue
            const key = captionKey(value)
            if (seen[key]) continue
            seen[key] = true
            values.push(value)
        }
        // The worker sends newest first. Demo inputs can also supply a clock.
        if (values.every(v => typeof v.updatedAt === "number" && isFinite(v.updatedAt)))
            values.sort((a,b) => b.updatedAt-a.updatedAt)
        return values.slice(0,3)
    }

    // --- 6. Confirmed dispatch facts ONLY (independent timestamps) ---------
    // Shape:
    //   {
    //     visual:     { state, detail, updatedAt }, // visual/regained/lost/reported/suspected
    //     search:     { state, updatedAt }, // active/ordered/standdown
    //     appearances: [ { subjectId, name, identityConfirmed, description, marking, updatedAt } ],
    //     appearance: { description, marking, updatedAt }, // legacy unattributed single report
    //     threat:     { label, certainty, updatedAt },
    //     tracker:    { active, state, hasNewLocation, label, updatedAt },
    //     location:   { place, direction, heading, source, updatedAt }, // directions kept as metadata only
    //     mobility:   { mode, model, vehicleClass, description, colorKey, colorLabel,
    //                   modelUpdatedAt, vehicleClassUpdatedAt, colorKeyUpdatedAt,
    //                   updatedAt },
    //     suspects:   { state, label, identified, updatedAt }, // identified/multiple/split
    //     deployments: [ { unit, stage, label, assetId, updatedAt } ],
    //     majorEvent: { kind, label, updatedAt }
    //   }
    property var status: null
    // The input snapshot stays public and unchanged. Only the presentation
    // retains its previous facts while moving out of the picture.
    property var displayedStatus: null
    property string displayedStatusSignature: ""
    property real retainedStatusTime: 0
    readonly property real displayTimeSec: statusPresence.exiting ? retainedStatusTime : currentTimeSec
    property bool presentationReady: false
    onDisplayedStatusChanged: { prepareGeometry(); Qt.callLater(arrangeStatusContent) }
    // A native HUD window may not have received a frame yet. Column positions
    // must be measured before the reveal, rather than waiting for render polish.
    function arrangeStatusContent() {
        function arrange(item) {
            for (const child of item.children) arrange(child)
            if (typeof item.forceLayout === "function") item.forceLayout()
        }
        arrange(statusContent)
    }
    onHasAnyStatusChanged: refreshStatusPresentation()
    function inputFact(value) {
        return value && value.updatedAt !== undefined && value.updatedAt !== null
            && !isNaN(value.updatedAt) && currentTimeSec >= Number(value.updatedAt)
    }
    function latestStatusUpdate(value) {
        if (!value) return -1
        let latest = -1
        function include(fact) {
            if (!fact) return
            for (const key of Object.keys(fact)) {
                if (key !== "updatedAt" && !key.endsWith("UpdatedAt")) continue
                const stamp = fact[key]
                if (stamp !== undefined && stamp !== null && !isNaN(stamp)
                    && Number(stamp) >= 0 && Number(stamp) <= currentTimeSec)
                    latest = Math.max(latest,Number(stamp))
            }
        }
        for (const key of ["visual","search","wantedStyle","threat","mobility","displayLocation","location",
                           "knownLocation","deploymentLocation","suspects","intelligenceUpdate"])
            include(value[key])
        const people = value.appearances != null ? value.appearances : value.appearance ? [value.appearance] : []
        for (const person of people) if (person.subjectId !== "suspect_c") include(person)
        for (const person of value.clothing || []) {
            if (person.subjectId === "suspect_c") continue
            for (const key of ["headgear","top","bottom","fullBody"]) include((person.parts || {})[key])
        }
        for (const item of value.deployments || []) if (item.stage !== "reported") include(item)
        for (const item of value.deploymentPlans || []) if (item.stage !== "reported") include(item)
        return latest
    }
    function inputStatusVisible(value) {
        if (!showStatus || !hasVideoArea || !value) return false
        const latest = latestStatusUpdate(value)
        if (latest < 0 || currentTimeSec-latest >= statusIdleTimeoutSec) return false
        if (inputFact(value.visual) && value.visual.state || inputFact(value.search) && value.search.state
            || inputFact(value.wantedStyle) || inputFact(value.threat) && value.threat.label
            || inputFact(value.mobility) && (value.mobility.description || value.mobility.mode)
            || locationForDisplay(value) !== null
            || inputFact(value.suspects) && ["identified","multiple","split"].indexOf(value.suspects.state)>=0) return true
        const people = value.appearances != null ? value.appearances : value.appearance ? [value.appearance] : []
        if (people.some(p => inputFact(p) && (p.description || p.marking || p.known === true
            || p.identityConfirmed === true))) return true
        if ((value.clothing || []).some(p => p.subjectId !== "suspect_c"
            && ["headgear","top","bottom","fullBody"].some(k => inputFact((p.parts || {})[k]) && p.parts[k].description))) return true
        return settledDeployments.some(item => availableDeploymentItems.some(current => current.unit === item.unit))
    }
    function refreshStatusPresentation() {
        if (!presentationReady) return
        // Input handlers may run before dependent bindings have refreshed.
        const incoming = inputStatusVisible(status), event = showStatus ? supportNotice : null
        if (incoming) {
            retainedStatusTime = currentTimeSec
            const nextRetained = settledDeployments.filter(item => availableDeploymentItems.some(current => current.unit === item.unit))
            if (JSON.stringify(retainedDeploymentItems) !== JSON.stringify(nextRetained))
                retainedDeploymentItems = nextRetained
            const nextSig = status ? JSON.stringify(status) : ""
            if (displayedStatus === null || nextSig !== displayedStatusSignature) {
                displayedStatusSignature = nextSig
                displayedStatus = status
            }
        }
        else if (!status && !statusPresence.shown && displayedStatus !== null) {
            displayedStatusSignature = ""
            displayedStatus = null; factRevisions = ({}); textColors = ({})
        }
        statusPresence.active = incoming
        if (event) majorPresence.content = event
        majorPresence.active = event !== null
    }
    readonly property bool hasContent: statusPresence.shown || majorPresence.shown || supportTransitionActive
        || captionBoxTop.shown
    readonly property int sideEnterMs: 360
    readonly property int sideExitMs: 300
    // Keep the side safety edge fixed: dot -> vertical line -> panel.
    // Layout uses the full dimensions; only the visible frame unfolds.
    function revealHeight(fullHeight, progress) {
        const seed = Math.min(2,fullHeight)
        const t = Math.max(0,Math.min(1,(progress-0.14)/0.22))
        return seed+(fullHeight-seed)*(1-Math.pow(1-t,3))
    }
    function revealWidth(fullWidth, progress) {
        const seed = Math.min(2,fullWidth)
        const t = Math.max(0,Math.min(1,(progress-0.36)/0.64))
        const ease = t < 0.5 ? 4*t*t*t : 1-Math.pow(-2*t+2,3)/2
        return seed+(fullWidth-seed)*ease
    }

    // Non-interactive guarantee: never steal focus or block Veyra mouse events
    focus: false
    activeFocusOnTab: false
    enabled: false

    // Lay out once in 1080p game coordinates, then scale with the picture.
    // Window size never changes the displayed facts, typography or wrapping.
    readonly property real vW: Math.max(0, videoRect.width)
    readonly property real vH: Math.max(0, videoRect.height)
    readonly property real hudScale: Math.min(vW/1920, vH/1080)
    readonly property real designWidth: hudScale > 0 ? vW/hudScale : 1920
    readonly property real designHeight: hudScale > 0 ? vH/hudScale : 1080
    readonly property bool hasVideoArea: hudScale > 0
    readonly property string layoutMode: "proportional"
    // v1.1 (Figma 12/10): title 13 Bold, values 12 Medium, labels/age 11,
    // radio speaker + line 13, original line 11. Icons are 16px.
    readonly property int pxHeadline: 13
    readonly property int pxBody: 12
    readonly property int pxMeta: 11
    readonly property int pxAge: 11
    readonly property int pxCaption: 13
    readonly property int pxSource: 11
    readonly property int clueIconSize: 16
    readonly property int clueGap: 6
    readonly property int supportChipHeight: 22
    function iconUrl(name) { return Qt.resolvedUrl("icons/" + name + ".svg") }
    // Shared grid: label, optional glyph, value and a right-aligned age column.
    readonly property int labelColumnWidth: Math.max(60, Math.ceil(Math.max(metaMetrics.advanceWidth("배치 지점"), metaMetrics.advanceWidth("확인 위치"), metaMetrics.advanceWidth("이동 수단"))) + 4)
    readonly property int glyphColumnWidth: 14
    readonly property int factGap: 7
    readonly property real chipHeight: Math.ceil(metaMetrics.height) + 6
    readonly property real smallBadgeHeight: Math.ceil(smallMetaMetrics.height) + 4
    // Reserve the full seconds/minutes range before the first clock tick.
    readonly property real ageColumnWidth: Math.ceil(ageMetrics.advanceWidth("999분 전"))
    readonly property real chipAgeColumnWidth: Math.ceil(Math.max(ageMetrics.advanceWidth("59초 전"), ageMetrics.advanceWidth("1분 전")))
    FontMetrics { id: metaMetrics; font.family: root.uiFont; font.pixelSize: root.pxMeta; font.weight: Font.Medium }
    FontMetrics { id: supportMetrics; font.family: root.uiFont; font.pixelSize: root.pxMeta; font.weight: Font.Medium }
    FontMetrics { id: depMetrics; font.family: root.uiFont; font.pixelSize: root.pxBody; font.weight: Font.Medium }
    FontMetrics { id: smallMetaMetrics; font.family: root.uiFont; font.pixelSize: Math.max(11,root.pxMeta-1); font.weight: Font.Medium }
    FontMetrics { id: ageMetrics; font.family: root.uiFont; font.pixelSize: root.pxMeta; font.weight: Font.Medium }

    FontLoader { id: policeChineseFont; source: "fonts/SourceHanSansSC-Medium.otf" }
    FontLoader { id: policeEnglishFont; source: "fonts/RobotoCondensed-Medium.ttf" }
    // v1.1: every HUD text uses SUIT (OFL, bundled in fonts/). The three weights
    // register one family, so Font.Normal/Medium/Bold pick the matching file.
    FontLoader { id: suitRegular; source: "fonts/SUIT-Regular.ttf" }
    FontLoader { id: suitMedium; source: "fonts/SUIT-Medium.ttf" }
    FontLoader { id: suitBold; source: "fonts/SUIT-Bold.ttf" }
    readonly property bool suitReady: suitMedium.status === FontLoader.Ready
    readonly property string uiFont: suitReady ? suitMedium.name
        : Qt.platform.os === "windows" ? "Malgun Gothic"
        : Qt.platform.os === "osx" ? "Apple SD Gothic Neo" : "Noto Sans CJK KR"
    // Qt on Windows can report the broader Roboto family for the same file.
    // Select the condensed family explicitly after the Medium face is loaded.
    readonly property string englishFont: suitReady ? suitMedium.name
        : policeEnglishFont.status === FontLoader.Ready ? "Roboto Condensed" : "sans-serif"
    // Radio lines only: width 93%, tracking +2% (Figma Radio Line).
    readonly property real radioStretch: 0.93
    readonly property real radioTracking: 0.02
    function captionFont(text) {
        return /[\u1100-\u11ff\u3130-\u318f\ua960-\ua97f\uac00-\ud7ff\u3400-\u9fff\uf900-\ufaff\u{20000}-\u{323af}]/u.test(text) ? uiFont : englishFont
    }
    onUiFontChanged: Qt.callLater(arrangeStatusContent)

    component HudText: Text {
        font.family: root.uiFont
        font.weight: Font.Medium
        // Rasterize curves at the final video-scaled pixel size. Avoid scaling
        // cached glyph bitmaps or filtering small distance-field glyphs.
        renderType: Text.CurveRendering
    }

    // v1.1 Clue Icon (icons/*.svg, 16px). Rasterized at the final video-scaled
    // size so 1440p/4K stay crisp.
    component ClueIcon: Image {
        property string name: ""
        readonly property int rasterPx: Math.ceil(root.clueIconSize*Math.max(1,root.hudScale)*Math.max(1,root.pixelRatio))
        width: root.clueIconSize
        height: root.clueIconSize
        source: name ? root.iconUrl(name) : ""
        sourceSize: Qt.size(rasterPx, rasterPx)
        fillMode: Image.PreserveAspectFit
        smooth: true
        asynchronous: false
    }

    // Keep layout on the 1080p design grid, but paint each glyph and the
    // panel outline at its displayed size. Canvas applies the window DPR.
    component HudCanvas: Item {
        id: artwork
        signal paint(var painter)
        readonly property real rasterScale: Math.max(1,root.hudScale)
        readonly property real pixelRatio: root.pixelRatio
        function requestPaint() { raster.requestPaint() }
        Canvas {
            id: raster
            objectName: "policeHudRaster"
            width: Math.ceil(artwork.width*artwork.rasterScale)
            height: Math.ceil(artwork.height*artwork.rasterScale)
            antialiasing: artwork.antialiasing
            transform: Scale {
                xScale: raster.width > 0 ? artwork.width/raster.width : 1
                yScale: raster.height > 0 ? artwork.height/raster.height : 1
            }
            onPaint: {
                if (artwork.width<=0 || artwork.height<=0) return
                const ctx=getContext("2d")
                ctx.reset()
                ctx.clearRect(0,0,width,height)
                ctx.scale(width/artwork.width,height/artwork.height)
                artwork.paint(ctx)
            }
        }
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onRasterScaleChanged: requestPaint()
        onPixelRatioChanged: requestPaint()
    }

    function dur(ms) { return reducedMotion ? 0 : ms }
    readonly property int radiusPanel: 0
    readonly property int statusCornerRadius: 0
    readonly property int captionCornerRadius: 0
    readonly property int statusOutlineWidth: 0
    readonly property int radiusBadge: 1
    readonly property int animEnterMs: 150
    readonly property int animExitMs: 200
    readonly property int layoutDurationMs: 240
    // Existing 1080p gameplay frames place the minimap between x=32 and x=332.
    readonly property real nativeMinimapWidth: 300
    readonly property int statusHorizontalPadding: 14
    property real statusMinWidth: 260
    property real statusMaxWidth: nativeMinimapWidth
    readonly property real captionMinWidth: Math.min(nativeMinimapWidth,captionWidthLimit)
    property real captionMaxWidth: 500
    property real statusMaxHeight: 520
    // Align with the native minimap's left edge in the 1080p game canvas.
    readonly property real hudLeftMargin: 32
    // Reserve the native health/stamina/focus stack even when its bars are hidden.
    readonly property real hudTopMargin: 140
    // Leave the lower-right native interaction prompts a clear bottom band.
    readonly property real hudBottomMargin: 132
    readonly property real statusWidthLimit: Math.max(0, Math.min(nativeMinimapWidth,statusMaxWidth, designWidth-2*hudLeftMargin))
    readonly property real captionWidthLimit: Math.max(0, Math.min(captionMaxWidth, designWidth-2*hudLeftMargin))
    readonly property real statusHeightLimit: Math.max(0, Math.min(statusMaxHeight,
        designHeight*0.74-hudTopMargin-(hudScale > 0 ? topInset/hudScale : 0)))
    FontMetrics { id: headlineMetrics; font.family: root.uiFont; font.pixelSize: root.pxHeadline; font.weight: Font.Bold }
    FontMetrics { id: badgeMetrics; font.family: root.uiFont; font.pixelSize: root.pxAge; font.weight: Font.Bold }
    function chipMeasure(label) { return metaMetrics.advanceWidth(label) + chipAgeColumnWidth + 38 }
    // These are upper bounds. Short reports use a compact card; long values
    // scroll inside the bounded column instead of extending into the picture.
    readonly property real desiredStatusWidth: {
        const values = [0], factColumns = labelColumnWidth+glyphColumnWidth+3*factGap
        if (visualObj || searchObj || wantedStyleObj)
            values.push(headlineMetrics.advanceWidth(headerTitle)+16+2*Math.max(badgeMetrics.advanceWidth(statusBadgeText())+12,
                primaryStatusUpdatedAt >= 0 ? ageMetrics.advanceWidth(formatAge(primaryStatusUpdatedAt,false)) : 0))
        // Long facts widen the board up to the minimap width, then slide.
        if (mobilityObj) values.push(clueIconSize+clueGap+metaMetrics.advanceWidth("이동 수단")+clueGap+clothingMetrics.advanceWidth(mobilityLabel))
        if (locationObj) {
            values.push(clueIconSize+clueGap+metaMetrics.advanceWidth("확인 위치")+clueGap+clothingMetrics.advanceWidth(koLocationLabel(locationObj.place)))
        }
        if (appearanceColumns.length || threatObj) {
            // Suspect row: [pair icon] heading … threat label (one line).
            values.push(clueIconSize+clueGap+clothingMetrics.advanceWidth(appearanceHeadingText)+8
                +(threatObj ? metaMetrics.advanceWidth(hudLabel(threatObj.label))+8 : 0))
            // People are one column: name line, then the identity line (slides) or one row per garment.
            if (appearanceColumns.length) {
                const personWidth = Math.max(...appearanceColumns.map(person => Math.max(clothingMetrics.advanceWidth(personTitle(person)),
                    clueIconSize+clueGap+clothingMetrics.advanceWidth(appearanceText(person)),
                    ...person.rows.map(row => clueIconSize+clueGap+clothingMetrics.advanceWidth(koFactLabel(row.description, "clothing"))))))
                values.push(peopleColumns*personWidth + (peopleColumns-1)*24)
            }
        }
        if (deploymentItems.length) {
            const slots = supportSlots(statusWidthLimit-2*statusHorizontalPadding)
            values.push(Math.max(...slots.map(c => c.x + c.w)))
        }
        return Math.ceil(Math.min(statusWidthLimit,Math.max(Math.min(statusMinWidth,statusWidthLimit),Math.max(...values)+2*statusHorizontalPadding)))
    }


    // One frame clock for all geometry. Keep fractional positions through
    // intermediate frames so scaled HUDs do not jump between whole pixels.
    // Retargeting preserves velocity; idle HUDs do not run a frame callback.
    property var motionScalars: []
    property bool geometryHolding: false
    property var previousStructure: []
    readonly property bool layoutAnimating: motionClock.running
    function structureKeys(value) {
        if (!value) return []
        const keys = ["visual", "search", "mobility", "location", "threat", "majorEvent"]
            .filter(key => !!value[key])
        for (const p of (value.clothing || [])) {
            keys.push("person:" + p.subjectId)
            for (const part of Object.keys(p.parts || {})) keys.push("clothing:"+p.subjectId+":"+part)
        }
        for (const p of (value.appearances || [])) keys.push("person:" + p.subjectId)
        for (const d of (value.deployments || [])) keys.push("unit:" + d.unit)
        return keys
    }
    function prepareGeometry() {
        const next = structureKeys(displayedStatus)
        const removed = previousStructure.some(key => next.indexOf(key) < 0)
        const added = next.some(key => previousStructure.indexOf(key) < 0)
        previousStructure = next
        if (removed && !reducedMotion) holdGeometry()
        else if (added || reducedMotion) { contractionDelay.stop(); geometryHolding = false }
    }
    function holdGeometry() {
        if (reducedMotion) return
        geometryHolding = true
        contractionDelay.restart()
    }
    Timer {
        id: contractionDelay; interval: 50
        onTriggered: { root.geometryHolding = false; motionClock.running = true }
    }
    FrameAnimation {
        id: motionClock
        running: false
        onTriggered: {
            let moving = false
            const dt = Math.min(frameTime, 0.05)
            for (const scalar of root.motionScalars) moving = scalar.step(dt) || moving
            running = moving
        }
    }
    component DampedScalar: QtObject {
        id: scalar
        property real target: 0
        property real value: 0
        property real velocity: 0
        property real omega: 28
        property bool ready: false
        property bool frozen: false
        property bool settleHidden: false
        property bool deferred: root.geometryHolding
        readonly property bool animating: !frozen && (Math.abs(target-value) > 0.01 || Math.abs(velocity) > 0.1)
        function snap() { value = target; velocity = 0 }
        function wake() {
            if (!ready) return
            if (root.reducedMotion || settleHidden) snap()
            else motionClock.running = true
        }
        function step(dt) {
            if (frozen || !ready) return false
            if (root.reducedMotion) { snap(); return false }
            if (!animating) return false
            if (deferred) return true
            const diff = value-target, c = velocity+omega*diff, decay = Math.exp(-omega*dt)
            value = target+(diff+c*dt)*decay
            velocity = (velocity-omega*c*dt)*decay
            if (Math.abs(value-target) < 0.01 && Math.abs(velocity) < 0.1) snap()
            return animating
        }
        onTargetChanged: wake()
        onFrozenChanged: wake()
        onSettleHiddenChanged: wake()
        onDeferredChanged: wake()
        Component.onCompleted: { snap(); ready = true; root.motionScalars = root.motionScalars.concat([scalar]) }
        Component.onDestruction: root.motionScalars = root.motionScalars.filter(item => item !== scalar)
        property Connections accessibility: Connections {
            target: root
            function onReducedMotionChanged() { scalar.wake() }
        }
    }
    component LayoutShift: Translate {
        id: layoutShift
        required property Item item
        property real lift: 0
        property bool frozen: false
        property DampedScalar position: DampedScalar {
            target: layoutShift.item.y; frozen: layoutShift.frozen
            settleHidden: !layoutShift.frozen && layoutShift.item.opacity < 0.01
        }
        property DampedScalar horizontal: DampedScalar { target: layoutShift.item.x; frozen: layoutShift.frozen }
        x: horizontal.value-item.x
        y: position.value-item.y+lift
    }
    component SidePresence: QtObject {
        id: side
        property bool active: false
        property bool shown: false
        property bool ready: false
        property real progress: 0
        property var content: null
        property bool revealReady: true
        property bool preparing: false
        readonly property bool entering: shown && active && progress < 1
        readonly property bool exiting: shown && !active
        signal preparingEntry()
        signal retired()
        function enterWhenReady() {
            if (!ready || !active || !shown || !revealReady || preparing || root.reducedMotion || motion.running) return
            motion.to = 1; motion.duration = Math.round(root.sideEnterMs*(1-progress))
            motion.easing.type = Easing.Linear; motion.start()
        }
        function refresh() {
            if (!ready) return
            motion.stop()
            if (root.reducedMotion) {
                progress = active ? 1 : 0; shown = active
                if (!active) { content = null; retired() }
            } else if (active) {
                if (!shown) {
                    preparing = true; shown = true; progress = 0
                    preparingEntry(); preparing = false
                }
                enterWhenReady()
            } else if (shown) {
                motion.to = 0; motion.duration = Math.round(root.sideExitMs*progress)
                motion.easing.type = Easing.Linear; motion.start()
            } else { content = null; retired() }
        }
        function dismiss() {
            motion.stop()
            progress = 0; shown = false; content = null
            retired()
        }
        property NumberAnimation motion: NumberAnimation {
            target: side; property: "progress"
            onFinished: if (!side.active) { side.shown = false; side.content = null; side.retired() }
        }
        onActiveChanged: Qt.callLater(refresh)
        onRevealReadyChanged: enterWhenReady()
        Component.onCompleted: { ready = true; refresh() }
        property Connections accessibility: Connections {
            target: root
            function onReducedMotionChanged() { side.refresh() }
        }
    }

    // Presentation-only retention: facts remain unchanged in the public status
    // snapshot. An exiting view keeps its last content for exactly its fade.
    component FactPresence: QtObject {
        id: presence
        property var source: null
        property var content: null
        readonly property bool active: !!source
        property bool shown: false
        property bool ready: false
        property bool wasActive: false
        property real level: 0
        property real lift: 0
        property int enterDelay: 35
        property bool revealReady: true
        property bool delayElapsed: false
        function revealWhenReady() {
            if (!active || !delayElapsed || !revealReady) return
            fade.to = 1; fade.duration = 140; fade.easing.type = Easing.OutCubic; fade.start()
            shift.to = 0; shift.duration = 140; shift.start()
            delayElapsed = false
        }
        function refresh() {
            if (!ready) return
            if (active) content = source
            if (active === wasActive) return
            wasActive = active
            entrance.stop(); fade.stop(); shift.stop()
            if (root.reducedMotion) {
                shown = active; level = active ? 1 : 0; lift = 0
                if (!active) content = null
                return
            }
            if (active) {
                if (!shown) { level = 0; lift = 4 }
                shown = true
                delayElapsed = false
                entrance.start()
            } else {
                fade.to = 0; fade.duration = 90; fade.easing.type = Easing.OutQuad; fade.start()
                shift.to = -2; shift.duration = 90; shift.start()
            }
        }
        property Timer entrance: Timer {
            interval: presence.enterDelay
            onTriggered: { presence.delayElapsed = true; presence.revealWhenReady() }
        }
        property NumberAnimation fade: NumberAnimation {
            target: presence; property: "level"
            onFinished: if (!presence.active) { presence.shown = false; presence.content = null }
        }
        property NumberAnimation shift: NumberAnimation {
            target: presence; property: "lift"; easing.type: Easing.OutCubic
        }
        onSourceChanged: refresh()
        onActiveChanged: refresh()
        onRevealReadyChanged: revealWhenReady()
        Component.onCompleted: { ready = true; refresh() }
        property Connections accessibility: Connections {
            target: root
            function onReducedMotionChanged() {
                if (!root.reducedMotion) return
                entrance.stop(); fade.stop(); shift.stop()
                presence.shown = presence.active; presence.level = presence.active ? 1 : 0; presence.lift = 0
                if (!presence.active) presence.content = null
            }
        }
    }
    component MotionBlock: Item {
        id: block
        default property alias contents: plane.data
        property alias source: presence.source
        readonly property var presented: presence.content
        readonly property bool active: presence.active
        property real bottomPadding: 0
        readonly property real naturalHeight: Math.ceil(plane.childrenRect.y+plane.childrenRect.height+bottomPadding)
        implicitHeight: active ? naturalHeight : 0
        height: implicitHeight
        visible: presence.shown
        opacity: presence.level
        transform: LayoutShift { item: block; frozen: !block.active; lift: presence.lift }
        FactPresence {
            id: presence
            // 35ms is the minimum lead. A newly inserted lower section waits
            // for its whole text area, so the moving plate never cuts a glyph.
            revealReady: statusCard.height+0.5 >= block.bottomInCard
        }
        readonly property real bottomInCard: {
            const geometryDependency = statusCard.height + y + naturalHeight
            return mapToItem(statusCard,0,0).y+naturalHeight
        }
        Item { id: plane; width: block.width; height: childrenRect.height }
    }

    // Repeater delegates can be recreated by an unrelated snapshot. Remember
    // each displayed fact's revision so only the changed fact animates.
    property var factRevisions: ({})
    component FactMotion: QtObject {
        id: cue
        objectName: "policeFactMotion"
        required property string factKey
        property string revision: ""
        property bool available: true
        property bool ready: false
        property real level: 1
        property real lift: 0
        property real highlight: 0
        readonly property bool motionAllowed: !root.reducedMotion
        property ParallelAnimation reveal: ParallelAnimation {
            NumberAnimation { target: cue; property: "level"; to: 1; duration: root.dur(120); easing.type: Easing.OutCubic }
            NumberAnimation { target: cue; property: "lift"; to: 0; duration: root.dur(120); easing.type: Easing.OutCubic }
            NumberAnimation { target: cue; property: "highlight"; to: 0; duration: root.dur(700); easing.type: Easing.OutCubic }
        }
        function refresh() {
            if (!ready || !available || !revision) return
            const changed = root.factRevisions[factKey] !== revision
            root.factRevisions[factKey] = revision
            if (changed && motionAllowed) {
                reveal.stop(); level = Math.min(level,0.45); lift = 2
                highlight = Math.max(highlight,0.13); reveal.start()
            }
        }
        onRevisionChanged: refresh()
        onAvailableChanged: refresh()
        onMotionAllowedChanged: {
            if (!motionAllowed) { reveal.stop(); level = 1; lift = 0; highlight = 0 }
        }
        Component.onCompleted: { ready = true; refresh() }
    }
    component ToneTransition: QtObject {
        id: tone
        required property color targetColor
        property color value: "transparent"
        property bool ready: false
        readonly property bool motionAllowed: !root.reducedMotion
        property int durationMs: 250
        property ColorAnimation shift: ColorAnimation {
            target: tone; property: "value"
            duration: root.dur(tone.durationMs)
        }
        function refresh() {
            if (!ready) return
            shift.stop()
            if (!motionAllowed) value = targetColor
            else { shift.to = targetColor; shift.restart() }
        }
        onTargetColorChanged: refresh()
        onMotionAllowedChanged: refresh()
        Component.onCompleted: { ready = true; value = targetColor }
    }
    property var textColors: ({})
    component FactText: HudText {
        id: inkText
        required property string inkKey
        property color targetInk: root.cInkPrimary
        property bool ready: false
        property color shade: "#C4C4C4"
        property int fadeMs: root.animEnterMs
        color: shade
        function refresh() {
            if (!ready) return
            const next = targetInk.toString()
            let record = root.textColors[inkKey]
            if (!record || record.target !== next) {
                record = {shade: record ? record.shade : next, target: next, until: Date.now()+root.dur(root.animEnterMs)}
                root.textColors[inkKey] = record
            }
            fadeMs = Math.max(0, record.until-Date.now())
            inkFade.stop()
            if (root.reducedMotion || fadeMs === 0) shade = targetInk
            else { inkFade.to = targetInk; inkFade.restart() }
        }
        ColorAnimation { id: inkFade; target: inkText; property: "shade"; duration: root.dur(inkText.fadeMs) }
        onShadeChanged: { if (ready && root.textColors[inkKey]) root.textColors[inkKey].shade = shade.toString() }
        onTargetInkChanged: refresh()
        Component.onCompleted: {
            shade = root.textColors[inkKey] ? root.textColors[inkKey].shade : targetInk
            ready = true; refresh()
        }
        Connections {
            target: root
            function onReducedMotionChanged() { if (root.reducedMotion) { inkFade.stop(); inkText.shade = inkText.targetInk } }
        }
    }

    // One clipped line shared by radio captions and long place names. Length
    // never affects panel geometry. Reduced motion uses static text slices.
    component DispatchTicker: Item {
        id: ticker
        property string text: ""
        property string richText: ""
        property string textObjectName: ""
        property string resetKey: ""
        property font font
        property color color: root.cInkPrimary
        property bool running: true
        property bool layoutSettled: !root.layoutAnimating
        property real pixelsPerSecond: 42
        property int startPauseMs: 1200
        property int endPauseMs: 1800
        property real offset: 0
        property bool centerShortText: true
        property int pageIndex: 0
        property bool ready: false
        property real xStretch: 1
        readonly property string singleLine: text.replace(/[\r\n]+/g, " ")
        readonly property real overflow: Math.max(0, Math.ceil(metrics.advanceWidth(singleLine)*xStretch)-width)
        readonly property bool motionAllowed: !root.reducedMotion
        readonly property var pages: {
            // Scrolling never needs pagination. Avoid measuring every prefix
            // again on each intermediate width during a live resize.
            if (motionAllowed) return [singleLine]
            const out = [], chars = Array.from(singleLine)
            let line = ""
            for (const ch of chars) {
                if (line && metrics.advanceWidth(line+ch)*xStretch > Math.max(1,width)) { out.push(line); line = "" }
                line += ch
            }
            if (line || !out.length) out.push(line)
            return out
        }
        FontMetrics { id: metrics; font: ticker.font }
        implicitHeight: Math.ceil(metrics.height)
        height: implicitHeight
        baselineOffset: tickerText.y + tickerText.baselineOffset
        clip: true
        Accessible.name: text
        function restart() {
            if (!ready) return
            scroll.stop(); offset = 0; pageIndex = 0
            if (running && visible && motionAllowed && layoutSettled && overflow > 0) scroll.start()
        }
        onTextChanged: Qt.callLater(restart)
        onResetKeyChanged: Qt.callLater(restart)
        onOverflowChanged: Qt.callLater(restart)
        onMotionAllowedChanged: restart()
        onRunningChanged: { if (running) restart(); else scroll.stop() }
        onLayoutSettledChanged: restart()
        onVisibleChanged: restart()
        Component.onCompleted: { ready = true; Qt.callLater(restart) }
        SequentialAnimation {
            id: scroll
            loops: Animation.Infinite
            PauseAnimation { duration: ticker.startPauseMs }
            NumberAnimation { target: ticker; property: "offset"; from: 0; to: ticker.overflow; duration: Math.max(1,Math.ceil(ticker.overflow/ticker.pixelsPerSecond*1000)); easing.type: Easing.Linear }
            PauseAnimation { duration: ticker.endPauseMs }
            PropertyAction { target: ticker; property: "offset"; value: 0 }
        }
        Timer {
            running: ticker.ready && ticker.running && ticker.visible && !ticker.motionAllowed && ticker.pages.length > 1
            repeat: true
            interval: Math.max(2000,ticker.pages[Math.min(ticker.pageIndex,ticker.pages.length-1)].length*200+800)
            onTriggered: ticker.pageIndex = (ticker.pageIndex+1)%ticker.pages.length
        }
        HudText {
            id: tickerText
            objectName: ticker.textObjectName
            readonly property rect inkBounds: metrics.tightBoundingRect(ticker.singleLine || "국")
            x: ticker.overflow > 0 ? -ticker.offset : ticker.centerShortText ? Math.max(0,(ticker.width-width*ticker.xStretch)/2) : 0
            y: (ticker.height-inkBounds.height)/2-baselineOffset-inkBounds.y
            transform: Scale { xScale: ticker.xStretch }
            text: ticker.motionAllowed
                ? (ticker.richText.replace(/<br\s*\/?>/gi," ") || root.escapeHtml(ticker.singleLine))
                : root.escapeHtml(ticker.pages[Math.min(ticker.pageIndex,ticker.pages.length-1)])
            textFormat: Text.StyledText
            font: ticker.font
            color: ticker.color
            wrapMode: Text.NoWrap
        }
    }

    // Match the user-provided wanted-star palette and hollow/filled states.
    // These presentation states come from confirmed facts, never pixel sampling.
    readonly property color wantedWhite: "#FFFFFF"
    readonly property color wantedGrey: "#999999"
    readonly property color wantedRed: "#ED2939"
    readonly property color supportAlertInk: "#D7635F"
    readonly property color wantedInactive: "#3B3B3B"
    readonly property var wantedStyleObj: displayedStatus && displayedStatus.wantedStyle
        && reportedFact(displayedStatus.wantedStyle) !== null
        ? displayedStatus.wantedStyle : null
    readonly property string wantedDisplayState: wantedStyleObj ? String(wantedStyleObj.state || "")
        : isVisualConfirmed ? "pursuit" : visualState === "lost" ? "visual_lost"
        : visualState === "reported" || visualState === "suspected" ? "reported" : "responding"
    readonly property bool wantedHeat: ["heat_known","heat_unknown"].indexOf(wantedDisplayState) >= 0
    readonly property bool wantedOutline: ["reported","heat_unknown"].indexOf(wantedDisplayState) >= 0
    readonly property color wantedTone: wantedDisplayState === "inactive" ? wantedInactive : wantedHeat ? wantedRed
        : ["pursuit","reported"].indexOf(wantedDisplayState) >= 0 ? wantedWhite : wantedGrey
    property real wantedPulse: 1
    property int wantedPulseStep: 0
    readonly property var wantedPulseLevels: [1.0, 0.5, 0.0, 0.5]
    readonly property bool wantedPulseActive: wantedDisplayState === "visual_lost" && !reducedMotion && hasAnyStatus
    onWantedPulseActiveChanged: {
        if (!wantedPulseActive) {
            wantedPulseStep = 0
            wantedPulse = 1
        }
    }
    Timer {
        id: wantedPulseTimer
        objectName: "wantedPulseTimer"
        interval: 250
        repeat: true
        running: root.wantedPulseActive
        onTriggered: {
            root.wantedPulseStep = (root.wantedPulseStep + 1) % root.wantedPulseLevels.length
            root.wantedPulse = root.wantedPulseLevels[root.wantedPulseStep]
        }
    }
    readonly property color wantedRailTone: wantedDisplayState === "visual_lost"
        ? Qt.rgba((153+102*wantedPulse)/255,(153+102*wantedPulse)/255,(153+102*wantedPulse)/255,1)
        : wantedTone
    function tintAlpha(color, alpha) {
        const c = Qt.darker(color, 1)
        return Qt.rgba(c.r,c.g,c.b,alpha)
    }
    // v1.1 board: #05080A 38% + blur 16 in Figma. The game video is a native
    // cutout QML cannot sample, so a solid fallback at the contract's 60% is used.
    readonly property color cPlateBg:       Qt.rgba(5/255,8/255,10/255,0.60)
    readonly property color cCaptionBg:     Qt.rgba(5/255,8/255,10/255,0.60)
    readonly property color cText2:         Qt.rgba(1,1,1,0.66)
    readonly property real  ageOpacity:     0.42
    readonly property color cThreatBg:      "#771818"
    readonly property color cPlateStroke:   tintAlpha(wantedRailTone,0.62)
    readonly property color cFrameStroke:   cPlateStroke
    readonly property color cCaptionStroke: "transparent"
    readonly property color cDivider:       Qt.rgba(1,1,1,0.10)
    readonly property color cInkPrimary:    wantedWhite
    readonly property color cInkSecondary:  "#C4C4C4"
    readonly property color cSourceText:    "#C4C4C4"
    readonly property color cInkMuted:      "#B5B9C0"
    readonly property color cInkStale:      "#B0B0B0"
    readonly property color cInkProvisional:"#AAAAAA"
    readonly property color cVisualLocked:  wantedWhite
    readonly property color cVisualLost:    wantedGrey
    readonly property color cSearch:        wantedGrey
    readonly property color cTracker:       wantedWhite
    readonly property color cTrackerBg:     Qt.rgba(1,1,1,0.06)
    readonly property color cTrackerBorder: Qt.rgba(1,1,1,0.24)
    readonly property color cRadioAccent:   wantedWhite
    readonly property color cRadioDraft:    wantedGrey
    readonly property color cNeutral:       wantedGrey
    readonly property color cDangerBg:      Qt.rgba(0.16,0.045,0.045,0.82)
    readonly property color cWarnBg:        cPlateBg

    // --- Helper functions for independent fact timing & formatting ---------
    function ageSec(updatedAt) {
        if (updatedAt === undefined || updatedAt === null || isNaN(updatedAt)) return -1
        return displayTimeSec - Number(updatedAt)
    }

    function isFreshEnough(updatedAt, maxSec) {
        const a = ageSec(updatedAt)
        return a >= 0 && a <= (maxSec !== undefined ? maxSec : factExpireSec)
    }

    function formatAge(updatedAt, shortMode) {
        const a = ageSec(updatedAt)
        if (a < 0) return ""
        const s = Math.floor(a)
        if (s < 1) return "방금"
        if (s >= 60) return Math.floor(s / 60) + "분 전"
        return s + "초 전"
    }

    function ageInk(updatedAt) {
        const a = ageSec(updatedAt)
        if (a < 0) return cInkMuted
        if (a <= 3) return cInkPrimary
        const grey = 255 - Math.min(1, (a-3)/27)*102
        return Qt.rgba(grey/255,grey/255,grey/255,1)
    }

    function factValueInk(updatedAt, forceMuted) {
        const a = ageSec(updatedAt)
        const fade = Math.max(0, Math.min(1, (a-3)/Math.max(1, factExpireSec-3)))
        // Keep old reports readable on the user-selected translucent plate.
        const grey = (255 - 79*fade)/255
        return Qt.rgba(grey,grey,grey,1)
    }

    function escapeHtml(str) {
        if (!str) return ""
        return String(str)
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
            .replace(/\r?\n/g, "<br/>")
    }

    function sourceLabel(src) {
        switch (src) {
        case "officer": return "경찰관 목격"
        case "witness": return "목격 신고"
        case "cctv":    return "CCTV 영상"
        case "tracker": return "추적기"
        default:        return ""
        }
    }

    function sourceShortLabel(src) {
        switch (src) {
        case "officer": return "경찰관"
        case "witness": return "신고"
        case "cctv":    return "CCTV"
        case "tracker": return "추적"
        default:        return ""
        }
    }

    // Reported facts are retained. Only freshness changes as time passes.
    // Expiration of a UI highlight must never imply that police forgot a fact.
    function reportedFact(value) {
        return value && value.updatedAt !== undefined && ageSec(value.updatedAt) >= 0 ? value : null
    }
    readonly property var visualObj: displayedStatus && displayedStatus.visual && displayedStatus.visual.state
                                      ? reportedFact(displayedStatus.visual) : null
    readonly property var searchObj: displayedStatus && displayedStatus.search && displayedStatus.search.state
                                      ? reportedFact(displayedStatus.search) : null
    readonly property string visualState: visualObj ? String(visualObj.state) : ""
    readonly property bool visualStale: visualObj !== null && !isFreshEnough(visualObj.updatedAt)
    readonly property bool isVisualConfirmed: !visualStale && (visualState === "visual" || visualState === "regained")
    readonly property bool isVisualLost: visualState === "lost"
    readonly property bool isStandDown: searchObj !== null && searchObj.state === "standdown"
    readonly property color visualAccent: wantedRailTone
    readonly property string visualIconState: wantedHeat ? "reported" : visualState
    readonly property string visualStateLabel: {
        switch (visualState) {
        case "visual": return "용의자 발견"
        case "regained": return "용의자 재발견"
        case "lost": return "용의자 놓침"
        case "reported": return "신고 접수"
        case "suspected": return "용의자 추정 발견"
        default: return visualObj && visualObj.detail ? hudLabel(visualObj.detail)
                       : searchObj ? (isStandDown ? "전 병력 철수" : "수색 상황") : ""
        }
    }
    readonly property string visualHeadline: visualStale ? "마지막: " + visualStateLabel : visualStateLabel
    readonly property string searchLabel: {
        if (!searchObj) return ""
        switch (searchObj.state) {
        case "active": return "수색 계속"
        case "ordered": return "수색 지시"
        case "standdown": return "철수 지시"
        default: return hudLabel(searchObj.label)
        }
    }
    // Merge compatible simultaneous reports, preserving distinct clocks when
    // the reports were made at different times. Never imply search from sight loss.
    readonly property bool mergeSearch: visualObj !== null && searchObj !== null
        && searchObj.state === "active" && visualState === "lost"
    readonly property bool searchSharesClock: mergeSearch && visualObj.updatedAt === searchObj.updatedAt
    readonly property real primaryStatusUpdatedAt: wantedStyleObj && (wantedHeat || !visualObj)
        ? wantedStyleObj.updatedAt : visualObj ? visualObj.updatedAt : -1
    readonly property string headerLabel: wantedHeat
        ? (wantedDisplayState === "heat_known" ? "지역 경계 · 인상착의 확보" : "지역 경계 · 인상착의 미확인")
        : visualHeadline + (mergeSearch ? " · " + searchLabel : "") || (wantedStyleObj
            ? wantedDisplayState === "reported" ? "신고 접수" : wantedDisplayState === "inactive" ? "미활성" : "출동 중" : "")

    readonly property var trackerObj: displayedStatus && displayedStatus.tracker && displayedStatus.tracker.state
                                       ? reportedFact(displayedStatus.tracker) : null
    readonly property bool trackerLost: trackerObj !== null && trackerObj.state === "lost"
    readonly property bool trackerStale: trackerObj !== null && !isFreshEnough(trackerObj.updatedAt)
    readonly property bool trackerMuted: trackerLost || trackerStale
    readonly property bool trackerHasNewLoc: trackerObj !== null && trackerObj.hasNewLocation === true
    readonly property string trackerLabel: trackerStale
        ? (trackerLost ? "신호 끊김 (이전 보고)" : trackerObj.state === "restored" ? "신호 복구 (이전 보고)" : "추적 신호 (이전 보고)")
        : trackerObj ? hudLabel(trackerObj.label ||
        (trackerLost ? "추적 신호 끊김" : trackerObj.state === "restored" ? "추적 신호 복구" : "추적 신호 정상")) : ""
    function locationForDisplay(value) {
        if (!value) return null
        const fact = value.displayLocation !== undefined ? value.displayLocation : value.location
        if (!fact || !String(fact.place || "").trim() || !reportedFact(fact)) return null
        const role = fact.role || "reported"
        const deployment = fact.kind === "deployment" || ["unit_destination","police_destination",
            "deployment_destination","support_destination","search_area","police_search_area",
            "roadblock_site","business_lockdown_area","unit_area","police_operating_area",
            "police_road_closure","police_breach_target","unit_search_area","unit_response_area",
            "police_watch_area","police_response_site","perimeter_area","road_closure",
            "roadblock_location","police_operation","verification_area","unit_position",
            "unit_location","police_position"].indexOf(role) >= 0
        if (!deployment && fact.kind !== "known" && ["reported","observed","last_seen","last_sighting",
            "last_reported","possible_sighting","possible_vicinity","recorded_sighting","last_reported_vicinity",
            "nearby","last_seen_generic_site","possible_presence","outside","beyond","suspect_at_large_area",
            "camera_sighting","entered_area","reported_inside","caller_reported","alarm_site","relative_position",
            "possible_location","incident","incident_site","last_reported_incident_site","possible_incident_site"].indexOf(role) < 0) return null
        // Direct sight suppresses known-location history, never police deployment.
        const visual = value.visual
        if (!deployment && visual && ["visual","regained"].indexOf(visual.state) >= 0
            && visual.timeScope !== "historical" && reportedFact(visual)
            && !(value.wantedStyle && ["heat_known","heat_unknown","inactive"].indexOf(value.wantedStyle.state)>=0)) {
            const point = value.deploymentLocation
            return point && reportedFact(point) && String(point.place || "").trim()
                ? Object.assign({},point,{kind:"deployment"}) : null
        }
        return Object.assign({},fact,{kind: deployment ? "deployment" : "known"})
    }
    readonly property var locationObj: locationForDisplay(displayedStatus)
    readonly property var mobilityObj: displayedStatus && displayedStatus.mobility && (displayedStatus.mobility.description || displayedStatus.mobility.mode)
                                        ? reportedFact(displayedStatus.mobility) : null
    // Translate only individually verified place names in compound location labels.
    function koLocationLabel(value) {
        return koFactLabel(value, "location")
    }
    function mobilityText(fact) {
        return fact ? koFactLabel(fact.description || fact.model || fact.vehicleClass
            || (fact.mode === "foot" ? "도보" : "차량 미확인"), "vehicle") : "차량 미확인"
    }
    readonly property string mobilityLabel: mobilityText(mobilityObj)
    readonly property var appearanceItems: {
        if (!displayedStatus) return []
        // An explicit list, including [], is authoritative. Never resurrect an
        // old aggregate description after the caller has cleared the people.
        const candidates = displayedStatus.appearances != null ? displayedStatus.appearances
            : displayedStatus.appearance ? [displayedStatus.appearance] : []
        return candidates.filter(item => item && (item.description || item.marking || item.known === true
            || item.identityConfirmed === true) && reportedFact(item) !== null)
    }
    // Kept for existing single-report callers; all rendering uses the list.
    readonly property var appearanceObj: appearanceItems.length > 0 ? appearanceItems[0] : null
    readonly property var clothingRows: {
        const rows = [], labels = {top: "상의", bottom: "하의", fullBody: "전신", headgear: "머리"}
        for (const person of (displayedStatus && displayedStatus.clothing || [])) {
            const parts = person.parts || {}
            // A full outfit occupies the torso/legs region. A newer separate
            // garment supersedes it; it never creates a fourth clothing row.
            const outfit = reportedFact(parts.fullBody)
            const separates = [parts.top,parts.bottom].filter(p => reportedFact(p) !== null)
            const useOutfit = outfit && separates.every(p => Number(p.updatedAt) <= Number(outfit.updatedAt))
            for (const key of (useOutfit ? ["headgear","fullBody"] : ["headgear","top","bottom"])) {
                const part = person.parts ? person.parts[key] : null
                if (!part || !part.description || reportedFact(part) === null) continue
                rows.push({part: key, label: labels[key], subjectId: person.subjectId,
                    description: koFactLabel(part.type || part.description || "", "clothing"), colorKey: part.colorKey || "",
                    colorLabel: koFactLabel(part.colorLabel || part.colorKey || "", "color"), updatedAt: part.updatedAt})
            }
        }
        return rows
    }
    function appearanceColumnKey(person, source) {
        return person.subjectId !== "unattributed" ? person.subjectId
            : "unattributed:" + source
    }
    readonly property var appearanceColumns: {
        const columns = appearanceItems.map(p => Object.assign({}, p,
            {rows: [], columnKey: appearanceColumnKey(p,"appearance")}))
        for (const person of (displayedStatus && displayedStatus.clothing || [])) {
            const rows = clothingRows.filter(r => r.subjectId === person.subjectId)
            if (!rows.length) continue
            const found = columns.find(p => p.subjectId === person.subjectId
                && (person.subjectId !== "unattributed" || person.reportId && p.reportId === person.reportId))
            if (found) found.rows = rows
            else columns.push(Object.assign({}, person, {rows: rows, columnKey: appearanceColumnKey(person,"clothing"),
                updatedAt: Math.min(...rows.map(r => r.updatedAt))}))
        }
        const rank = {suspect_a: 0, suspect_b: 1, suspect_single: 2, jason_duval: 3, lucia_caminos: 4}
        return columns.filter(p => p.subjectId !== "suspect_c")
            .sort((a,b) => (rank[a.subjectId] ?? 5) - (rank[b.subjectId] ?? 5)).slice(0,2)
    }
    // With two suspects the engine cannot bind unowned clothing to either person.
    // Keep it visible as its own "복장 (미확인)" block instead of dropping a third column.
    readonly property var unassignedClothingRows: appearanceColumns.filter(p => p.subjectId !== "unattributed").length >= 2
        ? clothingRows.filter(r => r.subjectId === "unattributed") : []
    readonly property int clothingRowCount: Math.min(3,Math.max(0,...appearanceColumns.map(p => p.rows.length)))
    readonly property real personColumnWidth: (statusContent.width - (appearanceColumns.length > 1 ? 24 : 0))
        / Math.min(2, Math.max(1, appearanceColumns.length))
    FontMetrics { id: clothingMetrics; font.family: root.uiFont; font.pixelSize: root.pxBody; font.weight: Font.Medium }
    function clothingBandHeight(key) {
        return Math.ceil(clothingMetrics.height + 2)
    }
    function clothingInk(part) {
        const hue = vehiclePaint[part.colorKey] || {"khaki":"#C8B887","heather grey":"#BDC1C8"}[part.colorKey]
        if (!hue) return factValueInk(part.updatedAt, false)
        const color = Qt.darker(hue,1), level = factValueInk(part.updatedAt,false).r
        return Qt.rgba(color.r*level,color.g*level,color.b*level,1)
    }
    function appearanceSubjectLabel(item) {
        if (item.identityConfirmed === true && String(item.name || "").trim()) return koFactLabel(item.name, "name")
        switch (item.subjectId) {
        case "suspect_a": return "용의자 A"
        case "suspect_b": return "용의자 B"
        case "suspect_single": return "용의자"
        default: return "용의자"
        }
    }
    function koAppearanceDescription(value) {
        return koFactLabel(value, "appearance")
    }
    function appearanceText(item) {
        const parts = [String(item.description || ""),String(item.marking || "")]
            .filter(text => text.trim().length > 0)
            .map(text => koAppearanceDescription(text))
        // Different source languages can describe the same marking. Deduplicate
        // only identical complete display strings; never discard partial facts.
        const unique = parts.filter((text,index,array) => array.indexOf(text) === index)
        return tidyIdentity(unique.join(" · ")) || (item.known === true ? "인상착의 확인" : "")
    }
    // The engine appends every reported attribute with " · ", so one person can read
    // "라틴계 여성 · 건장한 체형 · 여성 · 30대". Drop repeated or contained words
    // ("여성" inside "라틴계 여성") and order them ethnicity/gender, age, then the rest.
    function tidyIdentity(text) {
        const tokens = String(text || "").split(/\s*[·,，]\s*/).map(t => t.trim()).filter(t => t.length > 0)
        const kept = tokens.filter((t,i) => tokens.indexOf(t) === i
            && !tokens.some(o => o !== t && o.length > t.length && o.indexOf(t) >= 0))
        const rank = t => /(남성|여성|남자|여자)/.test(t) ? 0 : /(\d+\s*대|젊은|중년|노년|나이)/.test(t) ? 1 : 2
        return kept.map((t,i) => ({t: t, i: i})).sort((a,b) => rank(a.t)-rank(b.t) || a.i-b.i)
            .map(x => x.t).join(" · ")
    }
    readonly property var threatObj: displayedStatus && displayedStatus.threat && displayedStatus.threat.label
                                      ? reportedFact(displayedStatus.threat) : null
    readonly property var suspectsObj: displayedStatus && displayedStatus.suspects
        && ["identified", "multiple", "split"].indexOf(displayedStatus.suspects.state) >= 0
        ? reportedFact(displayedStatus.suspects) : null
    readonly property string locationKind: !locationObj ? "reported"
        : ["destination", "departure_location", "passed", "incident"].indexOf(locationObj.role) >= 0 ? locationObj.role
        : locationObj.source === "tracker" ? "tracker"
        : locationObj.source === "cctv" ? "cctv" : isVisualLost ? "last" : "reported"
    readonly property string locationLabel: locationObj && locationObj.kind === "deployment" ? "배치 지점" : "확인 위치"
    readonly property bool locationIsLastSeen: locationKind === "last"
    readonly property bool freshSensorLocation: locationObj !== null && isFreshEnough(locationObj.updatedAt)
        && (locationKind === "tracker" || locationKind === "cctv")
    readonly property color locationAccent: freshSensorLocation ? cTracker
        : locationIsLastSeen ? cInkSecondary : cInkMuted
    // Paint hues are lifted for legibility on the charcoal plate. They encode
    // the reported color family, not a sampled or guessed in-game RGB value.
    readonly property var vehiclePaint: ({
        "black": "#A6AAB2", "dark grey": "#A9ADB5", "grey": "#BDC1C8",
        "light grey": "#D9DCE1", "white": "#FAFAFA", "silver": "#D2D6DE",
        "dark silver": "#B2B9C6", "blue": "#83B9FF", "dark blue": "#8CA7EA",
        "light blue": "#9FD9F5", "green": "#90D595", "bright green": "#A3EB8B",
        "red": "#F28B86", "dark red": "#D69594", "bright red": "#FF9E8F",
        "orange": "#F2AD71", "dark orange": "#DCA478", "bright orange": "#FFC078",
        "yellow": "#E8D17A", "bright yellow": "#FAE78C", "gold": "#DFC384",
        "brown": "#C8A68A", "beige": "#DED0B5", "pink": "#F0A2C5", "purple": "#C6A7EB"
    })
    function mobilityColor(fact) {
        if (!fact) return cInkSecondary
        const hue = vehiclePaint[fact.colorKey || ""]
        if (!hue) return factValueInk(fact.updatedAt, false)
        const color = Qt.darker(hue,1), level = factValueInk(fact.updatedAt,false).r
        return Qt.rgba(color.r*level,color.g*level,color.b*level,1)
    }
    readonly property color mobilityInk: mobilityColor(mobilityObj)
    // Keep native stages in the snapshot, but use one vocabulary for the
    // displayed label, glyph, emphasis and ordering.
    function isRoadblockUnit(unit) {
        return ["路障", "roadblock", "roadblocks", "도로 차단"].indexOf(String(unit || "").trim().toLowerCase()) >= 0
    }
    function supportPhase(stage, unit, direction) {
        if (direction === "outbound" && ["requested","ordered","authorized"].indexOf(stage)>=0)
            return "outbound_order"
        if (isRoadblockUnit(unit) && (stage === "deploying" || stage === "on_scene")) return "on_scene"
        switch (stage) {
        case "requested": case "ordered": case "authorized":
        case "dispatched": case "expected": return isRoadblockUnit(unit) ? "pending" : "incoming"
        case "deploying": return isRoadblockUnit(unit) ? "on_scene" : "incoming"
        case "en_route": case "arriving": return "incoming"
        case "withdrawing": case "returning": return "leaving"
        case "refueling": case "unavailable": return "unavailable"
        default: return stage
        }
    }
    // v1.1 status badge (one solid tag at the left of the header).
    readonly property string statusBadgeKey: wantedHeat ? wantedDisplayState
        : wantedDisplayState === "pursuit" ? "pursuit"
        : wantedDisplayState === "visual_lost" ? "visual_lost"
        : wantedDisplayState === "reported" ? "reported"
        : wantedDisplayState === "inactive" ? "inactive" : "responding"
    function statusBadgeText() {
        switch (statusBadgeKey) {
        case "pursuit": return "추격"
        case "visual_lost": return "시야 상실"
        case "reported": return "신고 접수"
        case "heat_known": case "heat_unknown": return "지역 경계"
        case "inactive": return "미활성"
        default: return "출동 중"
        }
    }
    function statusBadgeColor() {
        switch (statusBadgeKey) {
        case "pursuit": return "#E46C9C"
        case "visual_lost": return "#9C6A82"
        case "reported": return "#8C74E0"
        case "heat_known": return "#FF3B4A"
        case "heat_unknown": return "#FF8A4C"
        case "inactive": return "#5A5F66"
        default: return "#5FD6BE"
        }
    }
    // Area-alert labels are split at " · ": badge "지역 경계" + title.
    readonly property string headerTitle: wantedHeat && headerLabel.indexOf(" · ") >= 0
        ? headerLabel.slice(headerLabel.indexOf(" · ")+3) : headerLabel
    // v1.1 support label (D): stroke colour by risk, white glyph, no circle.
    function stageIconName(stage, unit, direction) {
        switch (supportPhase(stage,unit,direction)) {
        case "incoming": return "stage-incoming"
        case "on_scene": return "stage-on-scene"
        case "leaving": case "withdrawn": case "outbound_order": return "stage-leaving"
        case "unavailable": return "stage-unavailable"
        case "deploying": return "stage-deploying"
        default: return "stage-pending"
        }
    }
    function stageTone(stage, unit, direction) {
        switch (supportPhase(stage,unit,direction)) {
        case "on_scene": return "#B5452E"
        case "leaving": case "withdrawn": case "outbound_order": return "#4E6E62"
        case "unavailable": return "#3A3F46"
        default: return "#94701A"
        }
    }
    function locationIconName(fact) {
        const src = fact ? String(fact.source || "") : ""
        return src === "cctv" ? "clue-cctv" : src === "tracker" ? "clue-tracker" : "clue-location"
    }
    function speakerIconName(role) {
        return role === "dispatcher" ? "speaker-dispatcher" : role === "officer" ? "speaker-officer"
            : role === "air_dispatch" ? "speaker-air" : "speaker-radio"
    }
    // Suspect row: count label when reported, otherwise the generic heading.
    readonly property string appearanceHeadingText: headingFromPerson ? personTitle(appearanceColumns[0]) : suspectsObj
        ? (suspectsObj.label ? hudLabel(suspectsObj.label)
            : suspectsObj.state === "multiple" || suspectsObj.state === "split" ? "다수 용의자" : "용의자")
        : "용의자"
    readonly property bool appearanceHeadingCount: suspectsObj !== null
        && (suspectsObj.state === "multiple" || suspectsObj.state === "split" || !!suspectsObj.label)
    // Person line 2: identity and every reported garment in one sliding line.
    // Person title: the reported appearance when known ("백인 남성 · 30대"),
    // otherwise the original label ("용의자", "용의자 A", confirmed name).
    function personTitle(p) {
        return p ? appearanceSubjectLabel(p) : ""
    }
    // The suspect row always keeps its heading ("용의자" / count) so the card keeps the
    // measured detail sections of tests/qml; the known appearance becomes the person title.
    readonly property bool headingFromPerson: false
    function personTitleShown(p, slot) {
        return !(headingFromPerson && slot === 0) && personTitle(p) !== "용의자"
    }
    // Height of one person block: name (unless generic) + appearance line (icon) + one row per garment.
    function personBlockHeight(p, slot) {
        if (!p) return 0
        const line = Math.max(clueIconSize, Math.ceil(clothingMetrics.height))
        const parts = [personTitleShown(p, slot) ? line : 0, appearanceText(p).length ? line : 0,
                       p.rows.length ? p.rows.length*(clothingBandHeight("")+2)-2 : 0].filter(h => h > 0)
        return parts.reduce((a,b) => a+b, 0) + 2*Math.max(0, parts.length-1)
    }
    // Two or more people sit side by side (two columns, original layout); one person uses the full row.
    readonly property int peopleColumns: appearanceColumns.length >= 2 ? 2 : 1
    function personOffset(slot) {
        let y = 0
        const rows = Math.floor(slot/peopleColumns)
        for (let r = 0; r < rows; ++r) {
            let h = 0
            for (let i = r*peopleColumns; i < Math.min((r+1)*peopleColumns, appearanceColumns.length); ++i)
                h = Math.max(h, personBlockHeight(appearanceColumns[i], i))
            if (h > 0) y += h + 8
        }
        return y
    }
    function personLine(item) {
        const parts = [appearanceText(item)].concat((item.rows || [])
            .map(row => koFactLabel(row.description, "clothing")))
            .filter(text => String(text).trim().length > 0)
        return parts.filter((text,index,array) => array.indexOf(text) === index).join(" · ")
    }
    function stageGlyph(stage, unit, direction) {
        switch (supportPhase(stage,unit,direction)) {
        case "pending": return "◷"
        case "incoming": return "→"
        case "on_scene": return "▲"
        case "leaving": case "withdrawn": case "outbound_order": return "↶"
        case "unavailable": return "⊘"
        case "deploying": return "»"
        default: return "·"
        }
    }
    // Korean presentation-only lookup. Raw metadata, keys, and status comparisons stay intact.
    // Unknown values are deliberately preserved. This is a fallback, not a replacement for metadata translation.
    readonly property var koDisplayTerms: ({
    "color": {
        "black": "검은색",
        "黑色": "검은색",
        "黑": "검은색",
        "dark grey": "짙은 회색",
        "dark gray": "짙은 회색",
        "深灰色": "짙은 회색",
        "grey": "회색",
        "gray": "회색",
        "灰色": "회색",
        "light grey": "연한 회색",
        "light gray": "연한 회색",
        "浅灰色": "연한 회색",
        "white": "흰색",
        "白色": "흰색",
        "白": "흰색",
        "silver": "은색",
        "银色": "은색",
        "dark silver": "짙은 은색",
        "深银色": "짙은 은색",
        "blue": "파란색",
        "蓝色": "파란색",
        "dark blue": "짙은 파란색",
        "深蓝色": "짙은 파란색",
        "navy": "남색",
        "light blue": "하늘색",
        "浅蓝色": "하늘색",
        "green": "초록색",
        "绿色": "초록색",
        "bright green": "밝은 초록색",
        "亮绿色": "밝은 초록색",
        "red": "빨간색",
        "红色": "빨간색",
        "dark red": "짙은 빨간색",
        "深红色": "짙은 빨간색",
        "bright red": "밝은 빨간색",
        "亮红色": "밝은 빨간색",
        "orange": "주황색",
        "橙色": "주황색",
        "dark orange": "짙은 주황색",
        "深橙色": "짙은 주황색",
        "bright orange": "밝은 주황색",
        "亮橙色": "밝은 주황색",
        "yellow": "노란색",
        "黄色": "노란색",
        "bright yellow": "밝은 노란색",
        "亮黄色": "밝은 노란색",
        "gold": "금색",
        "金色": "금색",
        "brown": "갈색",
        "棕色": "갈색",
        "褐色": "갈색",
        "beige": "베이지색",
        "米色": "베이지색",
        "pink": "분홍색",
        "粉色": "분홍색",
        "粉红色": "분홍색",
        "purple": "보라색",
        "紫色": "보라색",
        "khaki": "카키색",
        "卡其色": "카키색",
        "heather grey": "멜란지 회색",
        "heather gray": "멜란지 회색",
        "麻灰色": "멜란지 회색"
    },
    "vehicle": {
        "car": "자동차",
        "汽车": "자동차",
        "轿车": "승용차",
        "sedan": "세단",
        "三厢轿车": "세단",
        "suv": "SUV",
        "越野车": "SUV",
        "运动型多用途车": "SUV",
        "truck": "트럭",
        "卡车": "트럭",
        "pickup": "픽업트럭",
        "pickup truck": "픽업트럭",
        "皮卡": "픽업트럭",
        "皮卡车": "픽업트럭",
        "van": "밴",
        "厢式货车": "밴",
        "面包车": "밴",
        "minivan": "미니밴",
        "小型货车": "미니밴",
        "motorcycle": "오토바이",
        "motorbike": "오토바이",
        "摩托车": "오토바이",
        "bicycle": "자전거",
        "自行车": "자전거",
        "sports car": "스포츠카",
        "跑车": "스포츠카",
        "coupe": "쿠페",
        "双门轿车": "쿠페",
        "convertible": "컨버터블",
        "敞篷车": "컨버터블",
        "hatchback": "해치백",
        "两厢车": "해치백",
        "station wagon": "스테이션 왜건",
        "旅行车": "스테이션 왜건",
        "bus": "버스",
        "公交车": "버스",
        "公共汽车": "버스",
        "boat": "보트",
        "船": "보트",
        "helicopter": "헬리콥터",
        "直升机": "헬리콥터",
        "on foot": "도보",
        "foot": "도보",
        "徒步": "도보",
        "步行": "도보",
        "unknown vehicle": "차량 미확인",
        "未知车辆": "차량 미확인",
        "车辆不明": "차량 미확인"
    },
    "clothing": {
        "t-shirt": "티셔츠",
        "t shirt": "티셔츠",
        "tee": "티셔츠",
        "T恤": "티셔츠",
        "t恤": "티셔츠",
        "短袖T恤": "티셔츠",
        "短袖t恤": "티셔츠",
        "shirt": "셔츠",
        "衬衫": "셔츠",
        "tank top": "민소매",
        "背心": "민소매",
        "hoodie": "후드티",
        "连帽衫": "후드티",
        "连帽卫衣": "후드티",
        "sweatshirt": "맨투맨",
        "卫衣": "맨투맨",
        "jacket": "재킷",
        "夹克": "재킷",
        "coat": "코트",
        "外套": "코트",
        "大衣": "코트",
        "vest": "조끼",
        "马甲": "조끼",
        "sweater": "스웨터",
        "毛衣": "스웨터",
        "pants": "바지",
        "trousers": "바지",
        "长裤": "바지",
        "裤子": "바지",
        "jeans": "청바지",
        "牛仔裤": "청바지",
        "shorts": "반바지",
        "短裤": "반바지",
        "skirt": "치마",
        "裙子": "치마",
        "短裙": "치마",
        "dress": "원피스",
        "连衣裙": "원피스",
        "suit": "정장",
        "西装": "정장",
        "tracksuit": "트레이닝복",
        "运动服": "트레이닝복",
        "uniform": "제복",
        "制服": "제복",
        "hat": "모자",
        "帽子": "모자",
        "cap": "야구 모자",
        "baseball cap": "야구 모자",
        "棒球帽": "야구 모자",
        "鸭舌帽": "야구 모자",
        "beanie": "비니",
        "针织帽": "비니",
        "毛线帽": "비니",
        "helmet": "헬멧",
        "头盔": "헬멧",
        "mask": "마스크",
        "面罩": "마스크",
        "口罩": "마스크",
        "bandana": "반다나",
        "头巾": "두건",
        "shoes": "신발",
        "鞋子": "신발",
        "sneakers": "운동화",
        "运动鞋": "운동화",
        "boots": "부츠",
        "靴子": "부츠"
    },
    "appearance": {
        "male": "남성",
        "man": "남성",
        "男性": "남성",
        "男子": "남성",
        "female": "여성",
        "woman": "여성",
        "女性": "여성",
        "女子": "여성",
        "tall": "키가 큼",
        "高个子": "키가 큼",
        "高个": "키가 큼",
        "short stature": "키가 작음",
        "矮个子": "키가 작음",
        "thin": "마른 체형",
        "slim": "마른 체형",
        "瘦": "마른 체형",
        "偏瘦": "마른 체형",
        "heavyset": "비만 체형",
        "胖": "비만 체형",
        "肥胖": "비만 체형",
        "muscular": "근육질",
        "肌肉发达": "근육질",
        "bald": "대머리",
        "光头": "대머리",
        "秃头": "대머리",
        "short hair": "짧은 머리",
        "短发": "짧은 머리",
        "long hair": "긴 머리",
        "长发": "긴 머리",
        "curly hair": "곱슬머리",
        "卷发": "곱슬머리",
        "beard": "수염",
        "胡须": "수염",
        "胡子": "수염",
        "tattoo": "문신",
        "纹身": "문신",
        "scar": "흉터",
        "疤痕": "흉터",
        "glasses": "안경",
        "眼镜": "안경",
        "sunglasses": "선글라스",
        "太阳镜": "선글라스",
        "墨镜": "선글라스",
        "unknown appearance": "인상착의 미확인",
        "外貌不明": "인상착의 미확인"
    },
    "location": {
        "street": "도로",
        "街道": "도로",
        "intersection": "교차로",
        "十字路口": "교차로",
        "路口": "교차로",
        "parking lot": "주차장",
        "停车场": "주차장",
        "gas station": "주유소",
        "加油站": "주유소",
        "bridge": "다리",
        "桥梁": "다리",
        "highway": "고속도로",
        "高速公路": "고속도로",
        "alley": "골목",
        "小巷": "골목",
        "beach": "해변",
        "海滩": "해변",
        "airport": "공항",
        "机场": "공항",
        "port": "항구",
        "港口": "항구",
        "warehouse": "창고",
        "仓库": "창고",
        "hospital": "병원",
        "医院": "병원",
        "police station": "경찰서",
        "警察局": "경찰서",
        "construction site": "공사장",
        "建筑工地": "공사장",
        "residential area": "주택가",
        "住宅区": "주택가",
        "park": "공원",
        "公园": "공원",
        "unknown location": "위치 미확인",
        "位置不明": "위치 미확인",
        "vice city": "바이스 시티",
        "leonida": "리오나이다",
        "port gellhorn": "포트 겔혼",
        "grassrivers": "그래스리버스",
        "ambrosia": "앰브로시아",
        "mount kalaga": "칼라가산",
        "lummox county": "루먹스 카운티",
        "millport": "밀포트",
        "vice beach": "바이스 비치",
        "liberty city": "리버티 시티",
        "los santos": "로스 산토스",
        "san andreas": "산 안드레아스",
        "ocean beach": "오션 비치",
        "goose key": "구스 키",
        "lake leonida": "리오나이다 호수",
        "la perle": "라 페를",
        "key lento": "키 렌토",
        "port vice city": "바이스 시티 항구",
        "little cuba": "리틀 쿠바"
    }
})
    // Pass 03: exact English place/model labels from the shared project glossary.
    // Existing terms take precedence; ambiguous entries and bare road numbers omitted.
    readonly property var koProjectTerms: ({
    "location": {
        "24 hour parking": "24시간 주차장",
        "24-7 convenience store": "24-7 편의점",
        "24-7 gas station": "24-7 주유소",
        "24-7 supermarket": "24-7 슈퍼마켓",
        "3rd eye psychic": "서드 아이 사이킥",
        "40 winks motel": "40 윙크스 모텔",
        "a and l surf mart": "A 앤 L 서핑 용품점",
        "a better you": "어 베터 유",
        "abismo key": "아비스모 키",
        "abismo key state park": "아비스모 키 주립공원",
        "abismo saltings": "아비스모 염습지",
        "abismo wetlands": "아비스모 습지",
        "acacia st": "아카시아 스트리트",
        "adam russell jr. realty": "애덤 러셀 주니어 부동산",
        "adams-olson medical center": "애덤스 올슨 의료 센터",
        "adella whittaker condominium": "아델라 휘태커 콘도",
        "adelphia jewelry": "아델피아 주얼리",
        "admiral dr": "애드미럴 드라이브",
        "adriel's collision and repair shop": "에이드리얼스 자동차 사고 수리점",
        "advanced electrical supplies": "어드밴스드 전기용품점",
        "aggro feed and farm supply": "애그로 사료 및 농장용품점",
        "agnes burnett park": "애그니스 버넷 공원",
        "agricore mining group": "애그리코어 광업 그룹",
        "aguilar apartments": "아길라르 아파트",
        "aichi": "아이치",
        "aichi condominiums outdoor gym": "아이치 콘도 야외 체육관",
        "airport fast park": "에어포트 패스트 파크",
        "ajax gym": "에이잭스 체육관",
        "akio hotel": "아키오 호텔",
        "akio kitchen": "아키오 키친",
        "akushidento": "아쿠시덴토",
        "alameda theater": "알라메다 극장",
        "albany hotel and yacht club": "알바니 호텔 및 요트 클럽",
        "albert's bicycles supplies": "앨버츠 자전거 용품점",
        "alderney joe's": "올더니 조스",
        "aleja's cafe": "알레하스 카페",
        "aleta": "알레타",
        "alfred's luxury dry cleaners": "앨프리드 럭셔리 세탁소",
        "aline's thrift store": "알린스 중고품점",
        "all that glitters": "올 댓 글리터스",
        "allen and associates": "앨런 앤 어소시에이츠",
        "allied crystal factory": "얼라이드 크리스털 공장",
        "allied crystal refinery": "얼라이드 크리스털 정제소",
        "allied crystal sugar mill": "얼라이드 크리스털 제당 공장",
        "allure beauty supplies": "얼루어 미용용품점",
        "almond nail spa": "아몬드 네일 스파",
        "alpha gas station": "알파 주유소",
        "alpha rentals": "알파 렌털",
        "alpha sports": "알파 스포츠",
        "alpha tower": "알파 타워",
        "alvarez market and farm store": "알바레스 마켓 및 농산물점",
        "alvaro auto shop": "알바로 자동차 정비소",
        "amaranth peruvian flavors": "아마란스 페루비안 플레이버스",
        "amber's beauty salon": "앰버스 미용실",
        "ambrosia aviators": "앰브로시아 에비에이터스",
        "ambrosia community hall": "앰브로시아 커뮤니티 홀",
        "ambrosia copperheads football stadium": "앰브로시아 코퍼헤즈 미식축구 경기장",
        "ambrosia farms": "앰브로시아 농장",
        "ambrosia farms and ambrosia grain supply": "앰브로시아 농장 및 곡물 공급소",
        "ambrosia fire district": "앰브로시아 소방 관할 구역",
        "ambrosia flea market": "앰브로시아 벼룩시장",
        "ambrosia liquors": "앰브로시아 주류점",
        "ambrosia livestock auction": "앰브로시아 가축 경매장",
        "ambrosia livestock farm": "앰브로시아 가축 농장",
        "ambrosia police department": "앰브로시아 경찰서",
        "ambrosia raceway park": "앰브로시아 경주장",
        "ambrosia rodeo association": "앰브로시아 로데오 협회",
        "ambrosia tractor supply": "앰브로시아 트랙터 용품점",
        "ambrosia train station": "앰브로시아 기차역",
        "ambrosia water tower": "앰브로시아 급수탑",
        "amelia dean": "어밀리아 딘",
        "amelia ramirez": "어밀리아 라미레스",
        "american beauty store": "아메리칸 뷰티 스토어",
        "aminita rd": "아미니타 로드",
        "amworks landscaping": "앰웍스 조경",
        "ancient and native": "에인션트 앤 네이티브",
        "anderson murphy": "앤더슨 머피",
        "andre's auto repairs": "안드레스 자동차 정비소",
        "angel auto service": "엔젤 자동차 정비소",
        "angel wings emporium": "엔젤 윙스 엠포리엄",
        "angelo's": "안젤로스",
        "animal hospital of key lento": "키 렌토 동물병원",
        "anise kohl nutritionist": "애니스 콜 영양 상담소",
        "anna ackles": "애나 애클스",
        "annabelle hotel and suites": "애너벨 호텔 앤 스위트",
        "anthony's auto repair": "앤서니스 자동차 정비소",
        "antiques and art": "앤티크스 앤 아트",
        "antiqui-tease": "앤티퀴티즈",
        "antoinette cuban bakery": "앙투아네트 쿠바 베이커리",
        "antonio": "안토니오",
        "antonio's beach bar": "안토니오스 비치 바",
        "apollo aggregates": "아폴로 골재",
        "apollo aggregates factory": "아폴로 골재 공장",
        "apollo suites": "아폴로 스위트",
        "aqua jet water taxi": "아쿠아 제트 수상택시",
        "aquadisiac": "아쿠아디지액",
        "aralia court": "아랄리아 코트",
        "arc developments": "아크 디벨롭먼츠",
        "arcadia suites": "아르카디아 스위트",
        "arcadia towers": "아르카디아 타워",
        "archipelago apartments": "아키펠라고 아파트",
        "ardler house": "아들러 하우스",
        "ariadne apartments": "아리아드네 아파트",
        "ariadne arts cinema": "아리아드네 아트 시네마",
        "arlo's kitchen": "알로스 키친",
        "arowana st": "아로와나 스트리트",
        "arrest records": "어레스트 레코즈",
        "arrow gas station": "애로우 주유소",
        "arrow oil refinery": "애로 오일 정유소",
        "artemis suites": "아르테미스 스위트",
        "aruna apartments": "아루나 아파트",
        "ash ln": "애쉬 레인",
        "asian fusion": "아시안 퓨전",
        "at ease laundromat": "앳 이즈 빨래방",
        "atelier patrice": "아틀리에 파트리스",
        "atlantic ave": "애틀랜틱 애비뉴",
        "atlantic ct": "애틀랜틱 코트",
        "atlantic hostel": "애틀랜틱 호스텔",
        "atlantic island": "애틀랜틱 섬",
        "atlantis hotel": "애틀랜티스 호텔",
        "au courant": "오 쿠랑",
        "audacity": "오다시티",
        "augie's accounting solutions": "오기스 회계 사무소",
        "august hill farm": "어거스트 힐 농장",
        "august lamar": "오거스트 라마",
        "aunt zola's soul food": "앤트 졸라스 소울 푸드",
        "aural expert": "오럴 엑스퍼트",
        "aurora ln": "오로라 레인",
        "aurum condominiums": "오럼 콘도미니엄",
        "auto audio": "오토 오디오",
        "auto body shop": "자동차 외장 수리점",
        "auto shop service and repairs": "자동차 정비 및 수리점",
        "ava health and beauty": "에이바 헬스 앤 뷰티",
        "ava villas and gardens": "에이바 빌라 앤 가든스",
        "avarice petroleum": "애버리스 석유",
        "avery allen and co. aviation services": "에이버리 앨런 앤 코 항공 서비스",
        "avery pawn": "에이버리 전당포",
        "avis property": "에이비스 부동산",
        "ayoka jewelers": "아요카 보석상",
        "azalea st": "아잘레아 스트리트",
        "azelia st": "아젤리아 스트리트",
        "back on track chiropractic": "백 온 트랙 척추교정원",
        "back paddlers raw bar": "백 패들러스 로 바",
        "backyard barbers": "백야드 바버스",
        "badger": "배저",
        "badger data center": "배저 데이터 센터",
        "badger r and d office": "배저 연구개발 사무실",
        "badwater sound": "배드워터 해협",
        "bailey's bail bonds": "베일리스 보석 보증소",
        "baller world": "볼러 월드",
        "balsero": "발세로",
        "balsero marina": "발세로 마리나",
        "bam1 condominiums": "뱀1 콘도미니엄",
        "bank of liberty": "리버티 은행",
        "banner hotel and spa": "배너 호텔 앤 스파",
        "banquet bay marina": "뱅킷 베이 마리나",
        "banquet bay marina office": "뱅킷 베이 마리나 사무소",
        "bantam boxing gym": "밴텀 복싱 체육관",
        "baptiste food depot": "밥티스트 식료품 창고",
        "barbers cut and shave": "바버스 컷 앤 셰이브",
        "barentine dr": "바렌타인 드라이브",
        "bargain world": "바겐 월드",
        "bargueno": "바르게노",
        "barilotti": "바릴로티",
        "barlow st": "발로 스트리트",
        "barnacle ln": "바너클 레인",
        "barra rosa": "바라 로사",
        "barrage gun supply": "배러지 총기 용품점",
        "bartons department store": "바턴스 백화점",
        "basica living": "바시카 리빙",
        "basin dr": "베이슨 드라이브",
        "bastion st": "배스천 스트리트",
        "bates place": "베이츠 플레이스",
        "bay vista animal hospital": "베이 비스타 동물병원",
        "bayou": "바이유",
        "baypoint rd": "베이포인트 로드",
        "bayside": "베이사이드",
        "bayside dr": "베이사이드 드라이브",
        "bayside fashion": "베이사이드 패션",
        "bayside lofts condominium": "베이사이드 로프트 콘도",
        "bayview apartments": "베이뷰 아파트",
        "bayview ave": "베이뷰 애비뉴",
        "baywood rd": "베이우드 로드",
        "beach club cafe": "비치 클럽 카페",
        "beach fashion": "비치 패션",
        "beach please": "비치 플리즈",
        "beach rose apartments": "비치 로즈 아파트",
        "beach style": "비치 스타일",
        "beacon cir": "비컨 서클",
        "beacon lane market": "비컨 레인 마켓",
        "bean machine": "빈 머신",
        "beaumont apartments": "보몬트 아파트",
        "beaumont ave": "보몬트 애비뉴",
        "beaver hollow dr": "비버 할로우 드라이브",
        "bed head": "베드 헤드",
        "behind bars bike repair and coffee": "비하인드 바스 자전거 수리 및 커피",
        "belinda harrington public library": "벨린다 해링턴 공립 도서관",
        "bella fiorenza": "벨라 피오렌차",
        "belle de jour": "벨 드 주르",
        "bellina pizzeria": "벨리나 피자리아",
        "belpoint": "벨포인트",
        "belville": "벨빌",
        "belville community center": "벨빌 커뮤니티 센터",
        "belville police department": "벨빌 경찰서",
        "belville stripmall": "벨빌 상가",
        "benholm residence": "벤홀름 레지던스",
        "benito parts and performance": "베니토 파츠 앤 퍼포먼스",
        "bessie abel dance school": "베시 에이블 댄스 스쿨",
        "best priced electrical supplies": "베스트 프라이스드 전기용품점",
        "beta audio and electronics": "베타 오디오 앤 일렉트로닉스",
        "betsy's laundry service": "베치스 세탁 서비스",
        "between the lines": "비트윈 더 라인스",
        "bienvenidos mini market": "비엔베니도스 미니마트",
        "biff's gun supply": "비프스 총기 용품점",
        "big cat mansion": "빅 캣 맨션",
        "big day motel": "빅 데이 모텔",
        "big joe's auto glow": "빅 조스 오토 글로우",
        "big pine": "빅 파인",
        "big shots": "빅 샷츠",
        "big sleep america": "빅 슬립 아메리카",
        "big smoke cigar co.": "빅 스모크 시가 회사",
        "billie bob's": "빌리 밥스",
        "billie's key lento gift shop": "빌리스 키 렌토 기념품점",
        "bimyou": "빔유",
        "binco": "빈코",
        "binnacle st": "비너클 스트리트",
        "birch st": "버치 스트리트",
        "birchers medical center": "버처스 의료센터",
        "black bear cafe": "블랙 베어 카페",
        "black eagle": "블랙 이글",
        "black spot tattoo": "블랙 스폿 타투",
        "blanc and giroux": "블랑 앤 지루",
        "blazing rims": "블레이징 림스",
        "bleak boutique": "블리크 부티크",
        "blessed food market": "블레스드 식료품점",
        "block books": "블록 북스",
        "blood sugar tattoo": "블러드 슈거 타투",
        "blow zone lair": "블로 존 레어",
        "blue court banking": "블루 코트 뱅킹",
        "blue hamlet": "블루 햄릿",
        "blue horizon": "블루 호라이즌",
        "blue lobster": "블루 랍스터",
        "boardwalk hotel": "보드워크 호텔",
        "boat jumps": "보트 점프",
        "bobby hurricane's": "바비 허리케인스",
        "bobcat key": "밥캣 키",
        "bobcat key ranger station": "밥캣 키 관리소",
        "bodega de mora": "보데가 데 모라",
        "bodega de mora dj stage": "보데가 데 모라 DJ 무대",
        "bodega de mora tiki bar": "보데가 데 모라 티키 바",
        "bogwood rd": "보그우드 로드",
        "bohemia bar and kitchen": "보헤미아 바 앤 키친",
        "bohemia hotel": "보헤미아 호텔",
        "bonanza": "보난자",
        "bonding experience": "본딩 익스피리언스",
        "bonds bistro": "본즈 비스트로",
        "boneyard tattoo": "본야드 타투",
        "bonita ct": "보니타 코트",
        "bonnie's crafts and gifts": "보니스 공예 및 기념품점",
        "booger hooks": "부거 훅스",
        "boom club lounge": "붐 클럽 라운지",
        "booty rd": "부티 로드",
        "boundary rd": "바운더리 로드",
        "bounty plaza mall": "바운티 플라자 쇼핑몰",
        "bowsprit st": "보스프릿 스트리트",
        "box clever": "박스 클레버",
        "brandy carmine hotel": "브랜디 카마인 호텔",
        "brandy max": "브랜디 맥스",
        "brawls": "브롤스",
        "break inn": "브레이크 인",
        "breaker": "브레이커",
        "breakwater reservoir": "브레이크워터 저수지",
        "breeze paving": "브리즈 포장 공사",
        "brewtiful coffee co.": "브루티풀 커피 회사",
        "brian and bradley": "브라이언 앤 브래들리",
        "brian's boat works and marina": "브라이언스 보트 정비소 및 마리나",
        "bright spring apartments": "브라이트 스프링 아파트",
        "brilliant cuts": "브릴리언트 컷츠",
        "broken oak ranch": "브로큰 오크 목장",
        "broken spines": "브로큰 스파인스",
        "broker": "브로커",
        "brooks auto repair": "브룩스 자동차 정비소",
        "brooks boatworks": "브룩스 보트 정비소",
        "brooks healthcare medical center": "브룩스 헬스케어 의료 센터",
        "brothmans hot tub": "브로스먼스 온수 욕조",
        "bruised bones": "브루즈드 본스",
        "buck creek country store": "벅 크리크 컨트리 스토어",
        "buck creek county store": "벅 크리크 카운티 상점",
        "buck creek naturalist resort": "벅 크리크 내추럴리스트 리조트",
        "buck's jewelry and pawn shop": "벅스 보석점 및 전당포",
        "buckeye rd": "벅아이 로드",
        "buckhouse": "벅하우스",
        "buckme offices": "벅미 사무실",
        "buckskin swamp": "벅스킨 습지",
        "buddies autoparts": "버디스 자동차 부품점",
        "buddy's auto scrap": "버디스 자동차 폐차장",
        "bull": "불",
        "bull and buck steakhouse": "불 앤 벅 스테이크하우스",
        "bull circle real estate": "불 서클 부동산",
        "bulldog bus tours": "불독 버스 투어",
        "bullshark ln": "불샤크 레인",
        "bump and grind coffee": "범프 앤 그라인드 커피",
        "bunch farms": "번치 농장",
        "burger shot": "버거 샷",
        "bushwack rd": "부시왝 로드",
        "bushy-tails": "부시 테일스",
        "butterfly grove lofts": "버터플라이 그로브 로프트",
        "butternut rd": "버터넛 로드",
        "buttonwood sound": "버튼우드 해협",
        "c.h.o. appliances": "C.H.O. 가전제품점",
        "cabana beach store": "카바나 비치 스토어",
        "cabega st": "카베가 스트리트",
        "cafe christos": "카페 크리스토스",
        "cafe coyote": "카페 코요테",
        "cafe dangleberry": "카페 댕글베리",
        "cafe le perroquet": "카페 르 페로케",
        "cafe mirage": "카페 미라지",
        "cafe nautilus": "카페 노틸러스",
        "cafe orquidea": "카페 오르키데아",
        "cafe peacock": "카페 피콕",
        "cafe sorrento": "카페 소렌토",
        "cafeteria sofia": "카페테리아 소피아",
        "cafona boutique": "카포나 부티크",
        "calabro's italian steakhouse": "칼라브로스 이탈리안 스테이크하우스",
        "calder house": "칼더 하우스",
        "calderone ave": "칼데로네 애비뉴",
        "caleb's tires and repairs": "케일럽스 타이어 및 정비",
        "caledonia blvd": "칼레도니아 대로",
        "caliber watches and jewelry": "캘리버 시계 및 보석점",
        "calique": "칼리크",
        "callaway realty": "캘러웨이 부동산",
        "callisto restaurant and bar": "칼리스토 레스토랑 앤 바",
        "callus": "캘러스",
        "calypso ave": "칼립소 애비뉴",
        "calypso suites": "칼립소 스위트",
        "calypso's crab house": "칼립소스 크랩 하우스",
        "cameras and electronics": "카메라 및 전자제품점",
        "camp kelly trail office": "캠프 켈리 탐방로 사무소",
        "camp moonflower": "캠프 문플라워",
        "candy fish cruises ambrosia": "캔디 피시 크루즈 앰브로시아",
        "candy shore": "캔디 쇼어",
        "cane grocery": "케인 식료품점",
        "cangrejo st": "캉그레호 스트리트",
        "capella fine arts": "카펠라 미술관",
        "cappo appliances": "카포 가전제품점",
        "capri": "카프리",
        "capri beach": "카프리 비치",
        "capri brasserie": "카프리 브라세리",
        "capri chiropractic center": "카프리 척추교정 센터",
        "capri classic american muscle garage": "카프리 클래식 아메리칸 머슬 정비소",
        "capri cleaners": "카프리 세탁소",
        "capri concert hall": "카프리 콘서트홀",
        "capri country club": "카프리 컨트리 클럽",
        "capri cove": "카프리 코브",
        "capri fire department": "카프리 소방서",
        "capri hotel": "카프리 호텔",
        "capri insurance agency": "카프리 보험 대리점",
        "capri jewelry and coins": "카프리 주얼리 앤 코인스",
        "capri lake": "카프리 호수",
        "capri lodge": "카프리 로지",
        "capri police department": "카프리 경찰서",
        "capri prime realty": "카프리 프라임 부동산",
        "capri regional medical center": "카프리 지역 의료센터",
        "capri train station": "카프리 기차역",
        "capri water tower": "카프리 급수탑",
        "capri's corked wines": "카프리스 코크드 와인스",
        "capri's oldest building": "카프리에서 가장 오래된 건물",
        "capricorn cafe": "캐프리콘 카페",
        "captain bean coffee house": "캡틴 빈 커피 하우스",
        "captain starlings barber shop": "캡틴 스탈링스 이발소",
        "captain's pier": "캡틴스 부두",
        "cargo rd": "카고 로드",
        "caribbean cuisine": "캐리비안 퀴진",
        "carlo paolo gallery": "카를로 파올로 갤러리",
        "carter mining co.": "카터 광산 회사",
        "casa criolla": "카사 크리오야",
        "casa de empeno": "카사 데 엠페뇨",
        "casanova island": "카사노바 섬",
        "cash fast": "캐시 패스트",
        "cash flow payday loans": "캐시 플로 페이데이 론",
        "cassia st": "카시아 스트리트",
        "castro care incontinence products": "카스트로 케어 요실금 용품점",
        "catalan blvd": "카탈란 대로",
        "catalan island": "카탈란 섬",
        "catalan key": "카탈란 키",
        "catalan way": "카탈란 웨이",
        "catalano fine art": "카탈라노 미술관",
        "catalina apartments": "카탈리나 아파트",
        "catalyst realty": "캐털리스트 부동산",
        "catterline residences": "캐터라인 레지던스",
        "cavalry st": "캐벌리 스트리트",
        "cedar st": "시더 스트리트",
        "cell center": "셀 센터",
        "cell phone planet": "셀폰 플래닛",
        "cell phone zone": "셀폰 존",
        "cell space": "셀 스페이스",
        "cellerica empowerment center": "셀레리카 역량 강화 센터",
        "centro shopping mall": "센트로 쇼핑몰",
        "chacey's": "체이시스",
        "chang thai and sushi": "창 타이 앤 스시",
        "chariot empire suites": "채리엇 엠파이어 스위트",
        "chariot grand forum": "채리엇 그랜드 포럼",
        "chariot hotel": "채리엇 호텔",
        "charles j. trowell": "찰스 J. 트로웰",
        "charleston hotel and bar": "찰스턴 호텔 앤 바",
        "charleston hotel suites": "찰스턴 호텔 스위트",
        "charlie's kitchen": "찰리스 키친",
        "chasse dance studio": "샤세 댄스 스튜디오",
        "chastity ave": "채스티티 애비뉴",
        "chatfield storage and logistics": "챗필드 보관 및 물류",
        "che cavolo": "케 카볼로",
        "chemtrail pharmaceutical distribution": "켐트레일 의약품 유통센터",
        "chestnut dr": "체스트넛 드라이브",
        "chevalier mobile home community": "슈발리에 이동식 주택 단지",
        "chez lovelie restaurant": "셰 러블리 식당",
        "chickweed st": "칙위드 스트리트",
        "chicky's tiki bar": "치키스 티키 바",
        "chido": "치도",
        "chopping block": "초핑 블록",
        "chuck hapley's fishing marina": "척 해플리스 낚시 마리나",
        "chuck's recycling center": "척스 재활용 센터",
        "chuck's tackle and shot": "척스 낚시 및 사격용품점",
        "cicada ave": "시케이다 애비뉴",
        "city digital": "시티 디지털",
        "city diner": "시티 식당",
        "city of belville water treatment plant": "벨빌시 수처리 시설",
        "city of vice fire-rescue station 09": "바이스 시 소방구조대 09번 센터",
        "city of vice fire-rescue station 3": "바이스 시 3번 소방 구조대",
        "city of vice fire-rescue station 8": "바이스시 8번 소방구조대",
        "city picnic market": "시티 피크닉 마켓",
        "claim to frame": "클레임 투 프레임",
        "clam cafe": "클램 카페",
        "clarissa's villa": "클라리사의 빌라",
        "claws out": "클로스 아웃",
        "clay's fish camp": "클레이스 피시 캠프",
        "clay's mega mart": "클레이스 메가마트",
        "clinkers family jewels": "클링커스 패밀리 주얼스",
        "clip and fade": "클립 앤 페이드",
        "cloud heads": "클라우드 헤즈",
        "clovis way": "클로비스 웨이",
        "club capri": "클럽 카프리",
        "club x": "클럽 X",
        "cluckin' bell": "클러킹 벨",
        "coastal shipping logistics": "코스털 해운 물류",
        "coastal souvenirs": "코스털 기념품점",
        "coconut cove ct": "코코넛 코브 코트",
        "coconut thrift store": "코코넛 중고품점",
        "cole and simmons law office": "콜 앤 시먼스 법률 사무소",
        "colette french bakery": "콜레트 프렌치 베이커리",
        "colhoun house": "콜훈 하우스",
        "colonel crystal recreation center": "커널 크리스털 레크리에이션 센터",
        "colossal property management inc": "컬로설 부동산 관리 회사",
        "colton garage": "콜턴 차고",
        "community learning and recreational center": "지역 학습 및 여가 센터",
        "compass marine": "컴퍼스 마린",
        "conch king": "콩크 킹",
        "condatis": "콘다티스",
        "cone castle": "콘 캐슬",
        "congress inn hotel": "콩그레스 인 호텔",
        "connie's gifts": "코니스 기념품점",
        "contadino": "콘타디노",
        "contadino italian restaurant": "콘타디노 이탈리안 레스토랑",
        "continental hair and beauty center": "콘티넨털 헤어 앤 뷰티 센터",
        "cool beans": "쿨 빈스",
        "cooper and sons shipping": "쿠퍼 앤 선즈 해운",
        "cooper scott shipping co.": "쿠퍼 스콧 해운 회사",
        "copperhead sports bar": "코퍼헤드 스포츠 바",
        "copy shop": "복사 전문점",
        "copy stop": "카피 스톱",
        "cora technology": "코라 테크놀로지",
        "coral ave": "코럴 애비뉴",
        "coral king martial arts": "코럴 킹 무술 도장",
        "coral suites": "코럴 스위트",
        "coral wharf hotel and marina": "코럴 워프 호텔 앤 마리나",
        "cordelia hotel": "코델리아 호텔",
        "coriolis vice city": "코리올리스 바이스 시티",
        "corked wine bank": "코크드 와인 뱅크",
        "corn maze": "옥수수 미로",
        "cornhill farm": "콘힐 농장",
        "coro fashion": "코로 패션",
        "coronet beauty salon": "코로넷 미용실",
        "corsair key": "코세어 키",
        "cosmetic surgeon of capri": "카프리 성형외과",
        "cosmo suites": "코스모 스위트",
        "cospace": "코스페이스",
        "costa del sol": "코스타 델 솔",
        "cottonmouth lake": "코튼마우스 호수",
        "cottonmouth rd": "코튼마우스 로드",
        "courtland park tennis complex": "코틀랜드 파크 테니스 단지",
        "cousin carlo's": "커즌 카를로스",
        "cove bay condominiums": "코브 베이 콘도미니엄",
        "covgari": "코브가리",
        "cowling and sons welding and marine fabrication": "카울링 앤 선스 용접 및 선박 제작소",
        "crafts of the sea": "크래프츠 오브 더 시",
        "craw mama": "크로 마마",
        "creative market": "크리에이티브 마켓",
        "crescent apartments": "크레센트 아파트",
        "crescent ct": "크레센트 코트",
        "crespi": "크레스피",
        "crimson palms condominiums": "크림슨 팜스 콘도",
        "crimson wave": "크림슨 웨이브",
        "criollo way": "크리오요 웨이",
        "crockett ter": "크로켓 테라스",
        "cross my heart tattoos": "크로스 마이 하트 타투",
        "crossroad park minimall": "크로스로드 파크 미니몰",
        "crossroads inn saloon and restaurant": "크로스로드 인 살롱 앤 레스토랑",
        "crosstown": "크로스타운",
        "crosstown cutz": "크로스타운 컷츠",
        "crow's nest ln": "크로스 네스트 레인",
        "crude islands": "크루드 제도",
        "crystal field": "크리스털 필드",
        "cubera ln": "쿠베라 레인",
        "culture skateboarding": "컬처 스케이트보딩",
        "d st": "D 스트리트",
        "d. dante antiques": "D. 단테 골동품점",
        "daily grind": "데일리 그라인드",
        "daisy days": "데이지 데이즈",
        "dale's shopwell": "데일스 숍웰",
        "dalton island": "돌턴 섬",
        "dalton island club": "돌턴 섬 클럽",
        "dalton island ferry terminal": "돌턴 섬 여객선 터미널",
        "dalton island helipad": "돌턴 섬 헬리패드",
        "dalton island market": "돌턴 섬 마켓",
        "dalton island medical center": "돌턴 섬 의료 센터",
        "dalton island observatory": "돌턴 섬 전망대",
        "dalton island sculpture park": "돌턴 섬 조각 공원",
        "dalton opulence suites pool": "돌턴 오퓰런스 스위트 수영장",
        "dana's restaurant": "데이나스 레스토랑",
        "dancing lady tattoo cafe": "댄싱 레이디 타투 카페",
        "daniel porter": "대니얼 포터",
        "daniel's auto repair": "대니얼스 자동차 정비소",
        "dankworth and sons": "댕크워스 앤 선즈",
        "darcy's donuts": "다시스 도넛",
        "dark and stormy": "다크 앤 스토미",
        "dave's pit stop": "데이브스 피트 스톱",
        "dawghouse tattoo studio": "도그하우스 타투 스튜디오",
        "dawson farms": "도슨 농장",
        "day in day out": "데이 인 데이 아웃",
        "daydream designs": "데이드림 디자인스",
        "de leon cafe": "데 레온 카페",
        "de'luge swimwear": "델루지 수영복",
        "dean taylor and associates": "딘 테일러 앤 어소시에이츠",
        "decor district": "데코르 지구",
        "decor plaza": "데코 플라자",
        "decor plaza on 9": "데코 플라자 온 9",
        "defeeted": "디피티드",
        "del rio blvd": "델 리오 대로",
        "delamore bridge": "델라모어 다리",
        "delamore dr": "델라모어 드라이브",
        "delgado and sons": "델가도 앤 선즈",
        "delicioso mexican grill": "델리시오소 멕시칸 그릴",
        "delicious": "딜리셔스",
        "delights cabaret": "딜라이츠 카바레",
        "deliziosa cucina italiana": "델리치오사 쿠치나 이탈리아나",
        "delphino cir": "델피노 서클",
        "deluxe express": "디럭스 익스프레스",
        "dental advance": "덴털 어드밴스",
        "deshay's classic cuts": "데셰이스 클래식 컷츠",
        "desire hotel": "디자이어 호텔",
        "diago's fish market": "디아고스 수산시장",
        "diamond sands hotel": "다이아몬드 샌즈 호텔",
        "diaz dollar store": "디아즈 달러 스토어",
        "digital den": "디지털 덴",
        "dimension": "디멘션",
        "dimlit": "딤릿",
        "dionysus liquor": "디오니소스 주류점",
        "dirty rick's bikes": "더티 릭스 바이크",
        "discount eye care": "할인 안과",
        "discount liquor": "할인 주류점",
        "discount liquors": "디스카운트 주류점",
        "discount pharmacy": "할인 약국",
        "discovery st": "디스커버리 스트리트",
        "dive supplies": "다이빙 용품점",
        "djb shipyard": "DJB 조선소",
        "dock coal co.": "독 콜 회사",
        "dock of the bay condominiums": "독 오브 더 베이 콘도",
        "dockers american diner": "도커스 아메리칸 다이너",
        "doctor froogal": "닥터 프루걸",
        "dogwood st": "도그우드 스트리트",
        "doigt d'or": "두아 도르",
        "dollar barber": "달러 바버",
        "dollar dude": "달러 듀드",
        "dollar laundry": "달러 세탁소",
        "dollar pills": "달러 필스",
        "dolly and darrell zimmermann parking": "돌리 앤 대럴 짐머만 주차장",
        "dolos exotic car rental": "돌로스 고급차 대여점",
        "dolphin dr": "돌핀 드라이브",
        "dolphin king cruises and tours": "돌핀 킹 크루즈 앤 투어",
        "dome depot": "돔 디포",
        "domestic timbers": "도메스틱 팀버스",
        "dominoe st": "도미노 스트리트",
        "donald evans bail bonds": "도널드 에번스 보석 보증업체",
        "donald west medical center": "도널드 웨스트 의료 센터",
        "donovan banks and co.": "도너번 뱅크스 앤 코",
        "doodads": "두대즈",
        "dorado pawn shop": "도라도 전당포",
        "double cross rehabilitation center": "더블 크로스 재활 센터",
        "down the hatch": "다운 더 해치",
        "down time cafe": "다운 타임 카페",
        "down town pawn shop": "다운타운 전당포",
        "downtown city cafe": "다운타운 시티 카페",
        "downtown consulting group": "다운타운 컨설팅 그룹",
        "downtown dental": "다운타운 치과",
        "downtown fashion emporium": "다운타운 패션 엠포리엄",
        "downtown north office tower": "다운타운 노스 오피스 타워",
        "downtown tattoo co.": "다운타운 타투 회사",
        "doyle and carr": "도일 앤 카",
        "doyle hotel": "도일 호텔",
        "dr edna stewart optometrist": "에드나 스튜어트 검안소",
        "dr.john shunk cosmetic surgery": "존 셩크 박사 성형외과",
        "draper cove": "드레이퍼 코브",
        "draper island": "드레이퍼 섬",
        "draper island bridge": "드레이퍼 섬 다리",
        "draper refinery factory": "드레이퍼 정제 공장",
        "dream shoes": "드림 슈즈",
        "dream style": "드림 스타일",
        "dribble bubble tea": "드리블 버블티",
        "drift auto parts": "드리프트 자동차 부품점",
        "drip drops": "드립 드롭스",
        "driscoll tower": "드리스콜 타워",
        "druthers state bank": "드러더스 주립 은행",
        "dts transport services": "DTS 운송 서비스",
        "duke's iron boxing gym": "듀크스 아이언 복싱 체육관",
        "dunk's bar": "덩크스 바",
        "duriehill lodge": "듀리힐 로지",
        "dutch courage": "더치 커리지",
        "dynamix fitness": "다이너믹스 피트니스",
        "dystopia gallery": "디스토피아 갤러리",
        "e. m. hosiery": "E. M. 호저리",
        "eager beaver": "이거 비버",
        "eager beaver express": "이거 비버 익스프레스",
        "eagle shoal": "이글 숄",
        "earl's tobacco": "얼스 담배 가게",
        "earl's tractor parts": "얼스 트랙터 부품점",
        "east buckley dr": "동부 버클리 드라이브",
        "east canal st": "동부 커낼 스트리트",
        "east mariana ave": "동부 마리아나 애비뉴",
        "east pelican creek": "이스트 펠리컨 크리크",
        "east royale": "이스트 로얄",
        "east supply": "이스트 서플라이",
        "easy electronics": "이지 일렉트로닉스",
        "easy inn": "이지 인",
        "eclipse house": "이클립스 하우스",
        "eco box": "에코 박스",
        "eden hospice": "에덴 호스피스",
        "effluvia": "에플루비아",
        "egret hotel": "이그렛 호텔",
        "egret ln": "이그릿 레인",
        "el cubano cafe": "엘 쿠바노 카페",
        "el flamingo mexican grill": "엘 플라밍고 멕시칸 그릴",
        "el gato bakery and cafe": "엘 가토 베이커리 앤 카페",
        "el gran salon": "엘 그란 살론",
        "el joven blvd": "엘 호벤 대로",
        "el lado soleado condominiums": "엘 라도 솔레아도 콘도",
        "el partido": "엘 파르티도",
        "el pescado picante": "엘 페스카도 피칸테",
        "el zafador": "엘 사파도르",
        "eleanor and agnes": "엘리너 앤 애그니스",
        "electric boulevard": "일렉트릭 불러바드",
        "electric fang tattoo": "일렉트릭 팽 타투",
        "elegance hair salon": "엘레강스 헤어 살롱",
        "elements": "엘리먼츠",
        "elias auto repair": "일라이어스 자동차 정비소",
        "ella ford salon and spa": "엘라 포드 살롱 앤 스파",
        "elm row treatment center": "엘름 로 치료 센터",
        "elm st": "엘름 스트리트",
        "elwood lewis village": "엘우드 루이스 빌리지",
        "elwood lewis village mall": "엘우드 루이스 빌리지 몰",
        "emerald springs": "에메랄드 스프링스",
        "emerald springs country store": "에메랄드 스프링스 컨트리 스토어",
        "emerald springs dr": "에메랄드 스프링스 드라이브",
        "emerald springs ranch": "에메랄드 스프링스 목장",
        "emerald springs water tower": "에메랄드 스프링스 급수탑",
        "emile's in the bay": "에밀스 인 더 베이",
        "emilio's auto center": "에밀리오스 자동차 센터",
        "emilio's auto center food store": "에밀리오스 자동차 센터 식료품점",
        "emory ave": "에머리 애비뉴",
        "empowered electronics": "임파워드 전자제품점",
        "endless grind coffee bar": "엔들리스 그라인드 커피 바",
        "endzone": "엔드존",
        "enema": "에너마",
        "engel used appliances": "엥겔 중고 가전제품점",
        "eris": "에리스",
        "ernesto's pawn shop": "에르네스토스 전당포",
        "ernie's bar": "어니스 바",
        "escalera": "에스칼레라",
        "escalera st": "에스칼레라 스트리트",
        "esperanza insurance": "에스페란사 보험",
        "estates at lake bonner": "보너 호수 주택 단지",
        "eternity apartments": "이터니티 아파트",
        "etna gallery": "에트나 갤러리",
        "evans pipe and supply": "에번스 배관 및 자재점",
        "eve tanner": "이브 태너",
        "evelyn andrews antiques and collectibles": "에벌린 앤드루스 골동품 및 수집품점",
        "evergreen mall of waning sands": "웨이닝 샌즈 에버그린 몰",
        "evie and ivy": "이비 앤 아이비",
        "evoke": "이보크",
        "excelsior plaza": "엑셀시어 플라자",
        "expanse building": "익스팬스 빌딩",
        "express car wash": "익스프레스 세차장",
        "express global cargo": "익스프레스 글로벌 카고",
        "extremadura": "엑스트레마두라",
        "faba falafel": "파바 팔라펠",
        "fabiola's unisex salon": "파비올라스 남녀 공용 미용실",
        "fact hunt escape room": "팩트 헌트 방탈출 카페",
        "fairbanks": "페어뱅크스",
        "fairbanks pharmacy": "페어뱅크스 약국",
        "fairview dr": "페어뷰 드라이브",
        "faith rd": "페이스 로드",
        "fanny's liquor barn": "패니스 리커 반",
        "fantasia suites": "판타지아 스위트",
        "farm equipment rental": "농기계 대여점",
        "farmacia tu salud": "파르마시아 투 살루드",
        "farmer scrumpy's red apple orchard": "파머 스크럼피스 레드 애플 과수원",
        "farmers walk": "파머스 워크",
        "farmfix farm equipment and haulage repair": "팜픽스 농기계 및 운반 장비 정비소",
        "fashion paradise": "패션 파라다이스",
        "fast cash": "패스트 캐시",
        "fast eddie's pizza": "패스트 에디스 피자",
        "fate's brew": "페이츠 브루",
        "featherstone islands": "페더스톤 제도",
        "fenestra plaza": "페네스트라 플라자",
        "ferruccio tucci": "페루초 투치",
        "fiery tempeh": "파이어리 템페",
        "fifty fifty": "피프티 피프티",
        "fig st": "피그 스트리트",
        "finn's diner and bait": "핀스 식당 및 낚시 미끼점",
        "fintry prime realty": "핀트리 프라임 부동산",
        "fircroft capital": "퍼크로프트 캐피털",
        "firefly plaza": "파이어플라이 플라자",
        "first pointe": "퍼스트 포인트",
        "first rate car rental": "퍼스트 레이트 렌터카",
        "five a day": "파이브 어 데이",
        "flamingo island": "플라밍고 섬",
        "flamingo pkwy": "플라밍고 파크웨이",
        "flamingo's ice cream and shakes": "플라밍고스 아이스크림 앤 셰이크",
        "flash fm": "플래시 FM",
        "flawless beauty salon": "플로리스 미용실",
        "fleeca": "플리카",
        "fleeca bank": "플리카 은행",
        "fletcher building": "플레처 빌딩",
        "flip flop house": "플립 플롭 하우스",
        "flock": "플록",
        "florence and co": "플로렌스 앤 코",
        "fly city real estate": "플라이 시티 부동산",
        "flying bravo": "플라잉 브라보",
        "flying squirrel arts": "플라잉 스쿼럴 아츠",
        "flying whale seaplane adventures": "플라잉 웨일 수상비행기 체험",
        "fonseca plaza": "폰세카 플라자",
        "fontana motorsports": "폰타나 모터스포츠",
        "forbes marina": "포브스 마리나",
        "forelock stables": "포어록 마구간",
        "forest mill rd": "포레스트 밀 로드",
        "formosa ave": "포르모사 애비뉴",
        "forno italiano": "포르노 이탈리아노",
        "fortuna st": "포르투나 스트리트",
        "foster dental": "포스터 치과",
        "foster-milton industrial tools": "포스터 밀턴 산업 공구",
        "fourth down sports bar and grill": "포스 다운 스포츠 바 앤 그릴",
        "frampton islands": "프램프턴 제도",
        "francesco's pizza": "프란체스코스 피자",
        "franco's diner": "프랑코스 다이너",
        "frank's autocare": "프랭크스 오토케어",
        "frank's freight": "프랭크스 화물 운송",
        "frank's grillhouse": "프랭크스 그릴하우스",
        "frank's waffles": "프랭크스 와플",
        "fraser hotel": "프레이저 호텔",
        "freedom lounge": "프리덤 라운지",
        "freedom tattoo": "프리덤 타투",
        "freeway memorial": "프리웨이 기념관",
        "freightfate freight and storage solutions": "프레이트페이트 화물 및 보관 서비스",
        "fresco": "프레스코",
        "frills and fancy costume shop": "프릴스 앤 팬시 의상점",
        "frosty's icebox": "프로스티스 아이스박스",
        "fruit station": "프루트 스테이션",
        "fruta bomba motel": "프루타 봄바 모텔",
        "fubar tattoos": "푸바 타투",
        "fuji kitchen": "후지 키친",
        "fuki japanese buffet": "후키 일식 뷔페",
        "full circle bakery and deli": "풀 서클 베이커리 앤 델리",
        "full plate brasserie": "풀 플레이트 브라세리",
        "fupo auto parts": "FUPO 자동차 부품점",
        "future leonida art museum": "퓨처 리오나이다 미술관",
        "gable dr": "게이블 드라이브",
        "gabriel wexler": "가브리엘 웩슬러",
        "gadget hub": "개젯 허브",
        "galaxy mall of leonida": "리오나이다 갤럭시 쇼핑몰",
        "gale st": "게일 스트리트",
        "galerina st": "갈레리나 스트리트",
        "gallery 84": "갤러리 84",
        "gallery pl": "갤러리 플레이스",
        "gallivanter showroom": "갤리밴터 전시장",
        "game horde": "게임 호드",
        "garcia logistics": "가르시아 물류",
        "garth's boat repair": "가스 보트 정비소",
        "gator lake": "게이터 호수",
        "gator plaza": "게이터 플라자",
        "gator shack": "게이터 섀크",
        "gelato gents": "젤라토 젠츠",
        "gellhorn ave": "겔혼 애비뉴",
        "gellhorn fun fair": "겔혼 유원지",
        "gellhorn motorsports park": "겔혼 모터스포츠 공원",
        "gellhorn outfitters": "겔혼 아웃피터스",
        "gellhorn taxi": "겔혼 택시",
        "gemini tower": "제미니 타워",
        "general hardware": "제너럴 철물점",
        "genesis motel": "제네시스 모텔",
        "genoa cargo warehouse": "제노아 화물 창고",
        "get bento!": "겟 벤토!",
        "getaway cafe and deli": "겟어웨이 카페 앤 델리",
        "getz physio": "게츠 물리치료소",
        "gibson brothers co-operative banking": "깁슨 형제 협동 은행",
        "gifts a gogo": "기프트 어 고고",
        "giles hunt creative arts center": "자일스 헌트 창작 예술 센터",
        "gina's salon": "지나스 살롱",
        "giovanni": "조반니",
        "giovanni's pizza": "조반니 피자",
        "glamis hotel": "글래미스 호텔",
        "glamour clothing": "글래머 의류점",
        "glazed and confused": "글레이즈드 앤 컨퓨즈드",
        "glenwood ave": "글렌우드 애비뉴",
        "globe oil": "글로브 오일",
        "globe oil fuel depot": "글로브 오일 연료 저장소",
        "globe oil gas station": "글로브 오일 주유소",
        "globe oil pelican valley shale extraction fracking facility": "글로브 오일 펠리컨 밸리 셰일 채굴 시설",
        "globe oil plant": "글로브 오일 공장",
        "gloriana key": "글로리아나 키",
        "glow": "글로우",
        "glow up lighting": "글로 업 라이팅",
        "go postal": "고 포스탈",
        "go postal office": "고 포스탈 사무소",
        "going spare autoshop": "고잉 스페어 자동차 정비소",
        "gold coast development": "골드 코스트 개발",
        "golden 7 hot dog joint": "골든 7 핫도그점",
        "golden cactus mexican cantina": "골든 캑터스 멕시칸 칸티나",
        "golden deck": "골든 덱",
        "golden express": "골든 익스프레스",
        "golden shiner hardware": "골든 샤이너 철물점",
        "goliath global": "골리앗 글로벌",
        "goliath global cement factory": "골리앗 글로벌 시멘트 공장",
        "goliath global production site": "골리앗 글로벌 생산 시설",
        "good crop": "굿 크롭",
        "good nature vegan deli and desserts": "굿 네이처 비건 델리 앤 디저트",
        "good time taxi": "굿 타임 택시",
        "gourmet burgers ocean beach": "고메 버거스 오션 비치",
        "gowing rail bridge": "고잉 철교",
        "grace ave": "그레이스 애비뉴",
        "grace gallery": "그레이스 갤러리",
        "graham reed investments & banking": "그레이엄 리드 투자은행",
        "graham reed investments and banking": "그레이엄 리드 투자 금융",
        "grain of truth": "그레인 오브 트루스",
        "gran calidad en boat detailing": "그란 칼리다드 엔 보트 디테일링",
        "grand majestic aparthotel": "그랜드 마제스틱 아파트 호텔",
        "grand majestic aparthotel gym": "그랜드 머제스틱 아파트호텔 헬스장",
        "granger palm nursery": "그레인저 야자수 묘목장",
        "grant ashley gallery": "그랜트 애슐리 갤러리",
        "grape st": "그레이프 스트리트",
        "grasshook tattoo": "그래스훅 타투",
        "grassrivers ranch": "그래스리버스 목장",
        "grassrivers visitor center": "그래스리버스 방문자 센터",
        "gray storage": "그레이 보관소",
        "grayson": "그레이슨",
        "grayson assembly": "그레이슨 어셈블리",
        "grayson motel": "그레이슨 모텔",
        "great plain rd": "그레이트 플레인 로드",
        "greedy gary's": "그리디 개리스",
        "greenwood tower south": "그린우드 타워 남관",
        "grey knoll lake": "그레이 놀 호수",
        "grey matter": "그레이 매터",
        "griffin shooting range": "그리핀 사격장",
        "grime fighters restoration services": "그라임 파이터스 복구 서비스",
        "grinders": "그라인더스",
        "grisette ave": "그리제트 애비뉴",
        "grouper ln": "그루퍼 레인",
        "grubbies": "그러비스",
        "guilty": "길티",
        "gulf st": "걸프 스트리트",
        "guns aplenty": "건즈 어플렌티",
        "gunther griffin paper company": "건터 그리핀 제지 회사",
        "gunwale ln": "거널 레인",
        "gus cuts": "거스 컷츠",
        "hair by clair": "헤어 바이 클레어",
        "hal woods divorce lawyer": "할 우즈 이혼 전문 변호사 사무소",
        "hale spray tan": "헤일 스프레이 태닝",
        "half full cocktail bar": "하프 풀 칵테일 바",
        "ham": "햄",
        "hamilton fabrication": "해밀턴 제작소",
        "hamilton hotel": "해밀턴 호텔",
        "hamilton private health clinic": "해밀턴 개인 의료 클리닉",
        "hamlet": "햄릿",
        "hamlet city fire department": "햄릿시 소방서",
        "hamlet city police department": "햄릿시 경찰서",
        "hamlet community pharmacy": "햄릿 지역 약국",
        "hamlet correctional institution": "햄릿 교정시설",
        "hamlet dental care": "햄릿 치과",
        "hamlet homewares": "햄릿 생활용품점",
        "hamlet industrial storage": "햄릿 산업용 창고",
        "hamlet market": "햄릿 마켓",
        "hamlet medical center": "햄릿 의료센터",
        "hamlet pawn shop": "햄릿 전당포",
        "hamlet renaissance": "햄릿 르네상스",
        "hamlet scrap": "햄릿 폐품 처리장",
        "hamlet shopping plaza": "햄릿 쇼핑 플라자",
        "hamlet thrift": "햄릿 중고품점",
        "hamlet town hall": "햄릿 시청",
        "hamlet traders pawn shop": "햄릿 트레이더스 전당포",
        "hamlet water tower": "햄릿 급수탑",
        "hank's waffles": "행크스 와플",
        "hanson aviation inc": "핸슨 항공 회사",
        "hanson aviation inc.": "핸슨 항공 회사",
        "happy juice": "해피 주스",
        "happy patties": "해피 패티스",
        "harbor emergency response": "하버 긴급 대응 센터",
        "harbor environmental center": "하버 환경 센터",
        "harbor key loop": "하버 키 루프",
        "harbor sound dr": "하버 사운드 드라이브",
        "harbor st": "하버 스트리트",
        "harbor view ct": "하버 뷰 코트",
        "harborside ave": "하버사이드 애비뉴",
        "hardin building": "하딘 빌딩",
        "hardin road shopping district": "하딘 로드 상업 지구",
        "hardtail leathers": "하드테일 레더스",
        "hargrove antiques": "하그로브 골동품점",
        "harlequin hotel": "할리퀸 호텔",
        "harmony dr": "하모니 드라이브",
        "harmony plaza": "하모니 플라자",
        "harper apartments": "하퍼 아파트",
        "harper crematorium and funeral homes": "하퍼 화장장 및 장례식장",
        "harper industries": "하퍼 인더스트리즈",
        "harper psychiatry": "하퍼 정신건강의학과",
        "harper simmons legal services": "하퍼 시먼스 법률 사무소",
        "harrison b copeland community center": "해리슨 B 코플랜드 커뮤니티 센터",
        "harrison harbor": "해리슨 항구",
        "harrows ct": "해로스 코트",
        "harry's kitchen": "해리스 키친",
        "harvest community farmers' market": "하베스트 지역 농산물 시장",
        "harvest market": "하베스트 마켓",
        "hathaway apartments": "해서웨이 아파트",
        "hayseed swamp": "헤이시드 늪지",
        "hazelwood nursery": "헤이즐우드 묘목장",
        "health, self and happiness": "헬스 셀프 앤 해피니스",
        "heath": "히스",
        "heathcliff heights": "히스클리프 하이츠",
        "heavenly blue": "헤븐리 블루",
        "heavenly holes": "헤븐리 홀스",
        "hector's bait and tackle": "헥터스 낚시용품점",
        "henderson medical center": "헨더슨 의료 센터",
        "henry j edwards airport": "헨리 J 에드워즈 공항",
        "henry j edwards airport offices": "헨리 J 에드워즈 공항 사무실",
        "herman rosa m.d. certified plastic surgery": "허먼 로사 성형외과",
        "hickory rd": "히코리 로드",
        "hickston haul": "힉스턴 운송",
        "high rollers": "하이 롤러스",
        "high tide boat rentals": "하이 타이드 보트 대여점",
        "high tide hotel": "하이 타이드 호텔",
        "highball": "하이볼",
        "hillcroft pasture grayson preparation facility": "힐크로프트 패스처 그레이슨 준비 시설",
        "hillside winery": "힐사이드 와이너리",
        "hobart gallery": "호바트 갤러리",
        "hobbs milford": "홉스 밀퍼드",
        "hobbs milford tower": "홉스 밀퍼드 타워",
        "hobo household order": "호보 하우스홀드 오더",
        "hog stars": "호그 스타즈",
        "holden food store": "홀든 식료품점",
        "holy stone gift shop": "홀리 스톤 기념품점",
        "homeslice": "홈슬라이스",
        "honfleur": "옹플뢰르",
        "hoodwinks liquor bar": "후드윙크스 리커 바",
        "hook haven": "훅 헤이븐",
        "hook, line and sinker": "훅, 라인 앤 싱커",
        "hookah lounge": "후카 라운지",
        "hookers bait shop": "후커스 낚시 미끼점",
        "hops and malt brewing co": "홉스 앤 몰트 양조 회사",
        "hornback farm": "혼백 농장",
        "hortigro hydroponics": "호티그로 수경재배",
        "hot panda": "핫 판다",
        "hot skidz go-karting": "핫 스키즈 고카트장",
        "hotel bello": "호텔 벨로",
        "hotel cortez": "호텔 코르테즈",
        "hotel dixon": "호텔 딕슨",
        "hotel lola": "호텔 롤라",
        "hotel sapphire": "호텔 사파이어",
        "household order bin operations": "하우스홀드 오더 빈 오퍼레이션스",
        "howe dairy": "하우 낙농장",
        "huevo st": "우에보 스트리트",
        "hummingbird park": "허밍버드 공원",
        "hummingbird park baseball stadium": "허밍버드 공원 야구장",
        "hummingbird park pool": "허밍버드 공원 수영장",
        "hummingbird park tennis center": "허밍버드 공원 테니스 센터",
        "hunter powell hostel complex": "헌터 파월 호스텔 단지",
        "hurricane": "허리케인",
        "hyde island": "하이드 섬",
        "hyper ink": "하이퍼 잉크",
        "ibis ln": "아이비스 레인",
        "icegem diamonds and watches": "아이스젬 다이아몬드 및 시계",
        "ignatius rd": "이그나티우스 로드",
        "iliana's restaurant": "일리아나스 레스토랑",
        "ill eagle fireworks": "일 이글 폭죽점",
        "immaginazione": "이마지나치오네",
        "imogen's whisper": "이모젠스 위스퍼",
        "impedimental discount furniture wholesale": "임페디멘털 할인 가구 도매점",
        "imperial hotel": "임페리얼 호텔",
        "imperial mediterranean deli": "임페리얼 지중해 델리",
        "in house": "인 하우스",
        "in-n-out convenience store": "인앤아웃 편의점",
        "income tax rapid refunds": "소득세 신속 환급 센터",
        "indigo st": "인디고 스트리트",
        "infinity tower": "인피니티 타워",
        "ink again": "잉크 어게인",
        "inkomplete tattoo co.": "잉컴플리트 타투",
        "innovation hub": "이노베이션 허브",
        "insipid excavation": "인시피드 굴착 공사장",
        "international online unlimited": "인터내셔널 온라인 언리미티드",
        "iron and oak": "아이언 앤 오크",
        "irons building supply": "아이언스 건축자재점",
        "ironside brg": "아이언사이드 다리",
        "irradiate design": "이래디에이트 디자인",
        "irving fish market": "어빙 수산시장",
        "isabella's dollar store": "이사벨라스 달러 스토어",
        "isla tropical private club": "이슬라 트로피칼 프라이빗 클럽",
        "island dreams boat charters": "아일랜드 드림스 보트 대여점",
        "ivory towers on dalton island": "돌턴 섬 아이보리 타워",
        "ivy apartment homes": "아이비 아파트 홈스",
        "izakaya": "이자카야",
        "j and g market": "J 앤 G 마켓",
        "j.c. anglin united states courthouse": "J.C. 앵글린 미국 연방법원",
        "j.d.m international": "J.D.M 인터내셔널",
        "jack and trades": "잭 앤 트레이즈",
        "jack of hearts": "잭 오브 하츠",
        "jackals capri city": "재컬스 카프리 시티",
        "jackals grind cafe": "재컬스 그라인드 카페",
        "jackson firearms - ammunation": "잭슨 총포상 - 아뮤네이션",
        "jackson lane": "잭슨 레인",
        "jackson's barber shop": "잭슨스 이발소",
        "jackson's tire co": "잭슨스 타이어 회사",
        "jacob's tavern": "제이컵스 선술집",
        "jade nursery": "제이드 묘목장",
        "jakey's cafe": "제이키스 카페",
        "janjak's garage": "잔작스 차고",
        "janus": "제이너스",
        "jasmina blvd": "재스미나 대로",
        "jazz hotel": "재즈 호텔",
        "jd's fabrication": "JD 제작소",
        "jet set lifestyle photography": "제트 세트 라이프스타일 사진관",
        "jeudy's restaurant": "주디스 식당",
        "jia luxury condos": "지아 고급 콘도",
        "jiffirent": "지피렌트",
        "jim's mini mart": "짐스 미니마트",
        "jim's spirits and wine": "짐스 스피릿츠 앤 와인",
        "jinx hotel": "징크스 호텔",
        "jody's beauty parlor": "조디스 미용실",
        "joe amato restaurant": "조 아마토 레스토랑",
        "joel's plaza": "조엘스 플라자",
        "joey's seafood kitchen": "조이스 해산물 식당",
        "jojo's bait shop": "조조스 낚시 미끼점",
        "josefina perfect image": "호세피나 퍼펙트 이미지",
        "joseph shaw builders": "조지프 쇼 건설",
        "joyeria empenos": "호예리아 엠페뇨스",
        "judith mantovani": "주디스 만토바니",
        "juice loose factory": "주스 루스 공장",
        "juicy joe's": "주시 조스",
        "juliet terrance apartments": "줄리엣 테런스 아파트",
        "juliet terrence apartments": "줄리엣 테런스 아파트",
        "julio perez": "훌리오 페레스",
        "julius teaser": "줄리어스 티저",
        "jumbo dollar store": "점보 달러 스토어",
        "june import and export": "준 수출입 회사",
        "jupiter rd": "주피터 로드",
        "kadian pastures horse stables": "케이디언 패스처스 마구간",
        "kalaga reservoir": "칼라가 저수지",
        "kamar devon community center": "카마르 데번 커뮤니티 센터",
        "kanu kanu": "카누 카누",
        "kcr agricultural equipment": "KCR 농기계",
        "keelhaul ln": "킬홀 레인",
        "keep safe industrial storage": "킵 세이프 산업용 창고",
        "kelly county": "켈리 카운티",
        "kensinger tower": "켄싱어 타워",
        "key lento auto": "키 렌토 자동차 정비소",
        "key lento candy": "키 렌토 캔디",
        "key lento canoes and kayaks": "키 렌토 카누 및 카약",
        "key lento comfort": "키 렌토 컴포트",
        "key lento community center": "키 렌토 커뮤니티 센터",
        "key lento events": "키 렌토 이벤트",
        "key lento kahuna": "키 렌토 카후나",
        "key lento police department": "키 렌토 경찰서",
        "key lento tourist information": "키 렌토 관광 안내소",
        "keyline painters": "키라인 페인팅",
        "keys to the city taxis": "키스 투 더 시티 택시",
        "killer brows": "킬러 브라우스",
        "killtelligence provisions": "킬텔리전스 보급품점",
        "kindly way": "카인들리 웨이",
        "king gator adventure golf": "킹 게이터 어드벤처 골프",
        "king's crown hotel": "킹스 크라운 호텔",
        "kingpin bowling": "킹핀 볼링장",
        "kings crop watermelons": "킹스 크롭 수박",
        "kingsley's luxury goods": "킹즐리스 명품점",
        "kingston rd": "킹스턴 로드",
        "kington hotel": "킹턴 호텔",
        "kirkwood distribution": "커크우드 유통",
        "koko blvd": "코코 대로",
        "kowaachobee cafe and bar": "코와초비 카페 앤 바",
        "kowaachobee hotel": "코와초비 호텔",
        "kronos": "크로노스",
        "krystal inc electronics": "크리스털 전자제품점",
        "kurt's barber shop": "커츠 이발소",
        "l.t.d. food mart": "L.T.D. 푸드 마트",
        "l.t.d. gas": "L.T.D. 주유소",
        "l.t.d. gas station": "L.T.D. 주유소",
        "la cabine": "라 카빈",
        "la cascara motel": "라 카스카라 모텔",
        "la costa beach and pool resort": "라 코스타 비치 앤 풀 리조트",
        "la cueva": "라 쿠에바",
        "la madre cafeteria": "라 마드레 카페테리아",
        "la medusa": "라 메두사",
        "la medusa music stage": "라 메두사 음악 무대",
        "la perle coin laundry": "라 페를 코인 세탁소",
        "la reina lavanderia": "라 레이나 라반데리아",
        "la senora beauty salon": "라 세뇨라 미용실",
        "la vaca loca": "라 바카 로카",
        "la vaca sabrosa": "라 바카 사브로사",
        "la villette": "라 빌레트",
        "ladies boutik": "레이디스 부티크",
        "ladies who brunch": "레이디스 후 브런치",
        "lado del rio aparthotel": "라도 델 리오 아파트호텔",
        "ladybug handmade jewelry": "레이디버그 수제 장신구점",
        "lagoon": "라군",
        "lagoon holidays": "라군 홀리데이즈",
        "laguna ln": "라구나 레인",
        "lake tallaloko": "탈랄로코 호수",
        "lakeland mobile rv park": "레이크랜드 RV 주차장",
        "lakeside food market": "레이크사이드 식료품점",
        "lakeside real estate rentals": "레이크사이드 부동산 임대",
        "lakewood way": "레이크우드 웨이",
        "lampedusa": "람페두사",
        "land of plenty farms": "랜드 오브 플렌티 농장",
        "lando corp train cargo yard": "랜도 코프 철도 화물기지",
        "langosta st": "랑고스타 스트리트",
        "larry's lagoon": "래리스 라군",
        "las palomas restaurant": "라스 팔로마스 식당",
        "latchkey adult play center": "래치키 성인 놀이 센터",
        "latitude sunglasses": "래티튜드 선글라스",
        "laurie's cocktail": "로리스 칵테일",
        "lawrence ivory family medical building": "로런스 아이보리 가정의학 의료 빌딩",
        "lawson's scrap yard": "로슨스 폐품 처리장",
        "layin' ink": "레이인 잉크",
        "le delice boulangerie": "르 델리스 베이커리",
        "leaf links": "리프 링크스",
        "leaf links country club": "리프 링크스 컨트리 클럽",
        "leaf links country club and golf course": "리프 링크스 컨트리 클럽 및 골프장",
        "ledbury house": "레드버리 하우스",
        "ledford motorcycle workshop house": "레드퍼드 오토바이 정비소 건물",
        "lemon st": "레몬 스트리트",
        "lennie's diner": "레니스 식당",
        "leonard county": "레너드 카운티",
        "leonard county sheriff's office": "레너드 카운티 보안관청",
        "leonida auto world": "리오나이다 오토 월드",
        "leonida carrier ware space": "리오나이다 캐리어 창고",
        "leonida credit union": "리오나이다 신용협동조합",
        "leonida department of corrections": "리오나이다 교정국",
        "leonida department of state": "리오나이다 주무부",
        "leonida highway patrol": "리오나이다 고속도로 순찰대",
        "leonida industrial services": "리오나이다 산업 서비스",
        "leonida key lento mini mart": "리오나이다 키 렌토 미니마트",
        "leonida marine center": "리오나이다 마린 센터",
        "leonida national bank": "리오나이다 국립은행",
        "leonida point": "리오나이다 포인트",
        "leonida state prison": "리오나이다 주립 교도소",
        "lepiota way": "레피오타 웨이",
        "leroy's": "리로이스",
        "levelheaded machining co": "레벨헤디드 기계 가공 회사",
        "lewis st": "루이스 스트리트",
        "lewis's used cars": "루이스 중고차 매장",
        "liberty city burgers": "리버티 시티 버거스",
        "lickety split": "리커티 스플릿",
        "limit tower": "리밋 타워",
        "little cuba boat repair": "리틀 쿠바 보트 정비소",
        "little cuba cigar shop": "리틀 쿠바 시가 가게",
        "little cuba liquor": "리틀 쿠바 주류점",
        "little cuba souvenir store": "리틀 쿠바 기념품점",
        "little hardin island": "리틀 하딘 섬",
        "lobster lodge": "랍스터 로지",
        "loggerhead rd": "로거헤드 로드",
        "lola's cantina": "롤라스 칸티나",
        "lom bank": "LOM 은행",
        "longneck trl": "롱넥 트레일",
        "longship dr": "롱십 드라이브",
        "lookout ln": "룩아웃 레인",
        "lori scott hair and beauty": "로리 스콧 헤어 앤 뷰티",
        "los bollos": "로스 보요스",
        "lost vista trailer park": "로스트 비스타 트레일러 공원",
        "lou's bait and bits": "루스 낚시 미끼 및 용품점",
        "lovemunch": "러브먼치",
        "lpl power station": "LPL 발전소",
        "lpl substation": "LPL 변전소",
        "lpl substation building": "LPL 변전소 건물",
        "lpl terminal station": "LPL 터미널역",
        "lpl tortoise head power station": "LPL 토터스 헤드 발전소",
        "luccianos": "루치아노스",
        "lucretia law group": "루크레시아 법률 그룹",
        "lummox emergency services station 69": "루먹스 응급 서비스 69번 센터",
        "luxx apollo heights": "럭스 아폴로 하이츠",
        "luxx artemis heights": "럭스 아르테미스 하이츠",
        "magnolia rd": "매그놀리아 로드",
        "mahi st": "마히 스트리트",
        "maison estaque": "메종 에스타크",
        "mala exotic fruit farm": "말라 열대 과일 농장",
        "mallard rd": "맬러드 로드",
        "mama bean coffee": "마마 빈 커피",
        "mama cafe pizza": "마마 카페 피자",
        "mamey cir": "마메이 서클",
        "mamma cita's": "맘마 시타스",
        "manatee motel": "매너티 모텔",
        "mango cir": "망고 서클",
        "manifest reservoir": "매니페스트 저수지",
        "maple cafe": "메이플 카페",
        "maple ln": "메이플 레인",
        "marbles": "마블스",
        "mariana county": "마리아나 카운티",
        "mariana county sheriff's office": "마리아나 카운티 보안관청",
        "mariana's cafeteria": "마리아나스 카페테리아",
        "marina hotels": "마리나 호텔",
        "marina vista cir": "마리나 비스타 서클",
        "mariners hwy": "매리너스 고속도로",
        "mariposa ave": "마리포사 애비뉴",
        "mariposa bar": "마리포사 바",
        "maritime court": "매리타임 코트",
        "marlin motors": "말린 모터스",
        "maroon key": "마룬 키",
        "maroon key air force station": "마룬 키 공군 기지",
        "marshal's": "마셜스",
        "marshland animal park": "마시랜드 동물공원",
        "marvin's marine": "마빈스 마린",
        "marzoli italian cafe": "마르촐리 이탈리안 카페",
        "mastodon u.s.a": "마스토돈 U.S.A",
        "maven": "메이븐",
        "max hardware": "맥스 철물점",
        "maximo grill": "막시모 그릴",
        "mayhaw st": "메이호 스트리트",
        "maze bank": "메이즈 은행",
        "mckittrick farm": "맥키트릭 농장",
        "meadowlark rd": "메도라크 로드",
        "megamundo": "메가문도",
        "meridian apartments": "메리디언 아파트",
        "metro station - courthouse": "법원 지하철역",
        "metro station - crosstown": "크로스타운 지하철역",
        "metro station - downtown": "도심 지하철역",
        "metro station - downtown north": "도심 북부 지하철역",
        "metro station - manatees stadium": "매너티스 경기장 지하철역",
        "metro station - peacock bay": "피콕 베이 지하철역",
        "metro station - shoreline park": "쇼어라인 공원 지하철역",
        "metro station - tequesta": "테퀘스타 지하철역",
        "metro station - tequesta north": "테퀘스타 북부 지하철역",
        "metro station - vice city airport": "바이스 시티 공항 지하철역",
        "metro station - vice city airport central": "바이스 시티 공항 중앙 지하철역",
        "metro station - vice city airport village": "바이스 시티 공항 빌리지 지하철역",
        "metro station - vice city arts center": "바이스 시티 예술 센터 지하철역",
        "mezzasega espresso": "메차세가 에스프레소",
        "mile zero airbase": "마일 제로 비행장",
        "milk king": "밀크 킹",
        "mill station radar base": "밀 스테이션 레이더 기지",
        "millport train station": "밀포트 기차역",
        "mirimar dr": "미리마르 드라이브",
        "modern industry design": "모던 인더스트리 디자인",
        "mojito mae's": "모히토 메이스",
        "montana verde apartments": "몬타나 베르데 아파트",
        "moonstone boutique": "문스톤 부티크",
        "moonstone hwy": "문스톤 고속도로",
        "morell farm": "모렐 농장",
        "mortal coils tattoo": "모털 코일스 타투",
        "mount hailes country club": "헤일스산 컨트리 클럽",
        "municipal metals": "뮤니시펄 메탈스",
        "muscle sands": "머슬 샌즈",
        "nail candy": "네일 캔디",
        "national coast guard": "해안경비대",
        "nauticus condominiums": "노티커스 콘도",
        "nautilus ln": "노틸러스 레인",
        "ne 10th st": "북동 10번 스트리트",
        "ne 13th st": "북동 13번 스트리트",
        "ne 14th st": "북동 14번 스트리트",
        "ne 15th st": "북동 15번 스트리트",
        "ne 16th st": "북동 16번 스트리트",
        "ne 17th st": "북동 17번 스트리트",
        "ne 17th st ext": "북동 17번 스트리트 연장 구간",
        "ne 18th st": "북동 18번 스트리트",
        "ne 19th st": "북동 19번 스트리트",
        "ne 19th st ext": "북동 19번 스트리트 연장 구간",
        "ne 1st ave": "북동 1번 애비뉴",
        "ne 1st st": "북동 1번 스트리트",
        "ne 20th st": "북동 20번 스트리트",
        "ne 2nd ave": "북동 2번 애비뉴",
        "ne 2nd st": "북동 2번 스트리트",
        "ne 3rd ave": "북동 3번 애비뉴",
        "ne 3rd st": "북동 3번 스트리트",
        "ne 4th ave": "북동 4번 애비뉴",
        "ne 4th st": "북동 4번 스트리트",
        "ne 5th ave": "북동 5번 애비뉴",
        "ne 5th st": "북동 5번 스트리트",
        "ne 6th ave": "북동 6번 애비뉴",
        "ne 6th st": "북동 6번 스트리트",
        "ne 7th st": "북동 7번 스트리트",
        "ne 9th st": "북동 9번 스트리트",
        "ne vice ct": "북동 바이스 코트",
        "neo paloma apartments": "네오 팔로마 아파트",
        "neptune circle": "넵튠 서클",
        "new avalon apartments": "뉴 아발론 아파트",
        "new quay plaza": "뉴 키 플라자",
        "new wave customs and repairs": "뉴 웨이브 커스텀 및 정비소",
        "nifty threads island wear": "니프티 스레즈 아일랜드 웨어",
        "nine1nine": "나인1나인",
        "nola": "놀라",
        "nolan center parking": "놀런 센터 주차장",
        "north cunningham dr": "북부 커닝햄 드라이브",
        "north thompson ave": "북부 톰슨 애비뉴",
        "north vice ave": "북부 바이스 애비뉴",
        "northbrook dr": "노스브룩 드라이브",
        "northside ave": "노스사이드 애비뉴",
        "nova auto repair": "노바 자동차 정비소",
        "novella art store": "노벨라 미술용품점",
        "novella fruit farms": "노벨라 과일 농장",
        "nw 10th ave": "북서 10번 애비뉴",
        "nw 11th pl": "북서 11번 플레이스",
        "nw 11th st": "북서 11번 스트리트",
        "nw 12th ave": "북서 12번 애비뉴",
        "nw 12th st": "북서 12번 스트리트",
        "nw 13th ave": "북서 13번 애비뉴",
        "nw 13th st": "북서 13번 스트리트",
        "nw 14th ave": "북서 14번 애비뉴",
        "nw 15th ave": "북서 15번 애비뉴",
        "nw 15th st": "북서 15번 스트리트",
        "nw 16th ave": "북서 16번 애비뉴",
        "nw 16th st": "북서 16번 스트리트",
        "nw 17th ave": "북서 17번 애비뉴",
        "nw 17th st": "북서 17번 스트리트",
        "nw 18th ave": "북서 18번 애비뉴",
        "nw 18th st": "북서 18번 스트리트",
        "nw 19th st": "북서 19번 스트리트",
        "nw 1st ave": "북서 1번 애비뉴",
        "nw 1st st": "북서 1번 스트리트",
        "nw 20th st": "북서 20번 스트리트",
        "nw 21st pl": "북서 21번 플레이스",
        "nw 22nd pl": "북서 22번 플레이스",
        "nw 23rd way": "북서 23번 웨이",
        "nw 24th pl": "북서 24번 플레이스",
        "nw 26th st": "북서 26번 스트리트",
        "nw 27th st": "북서 27번 스트리트",
        "nw 2nd ave": "북서 2번 애비뉴",
        "nw 2nd st": "북서 2번 스트리트",
        "nw 3rd ave": "북서 3번 애비뉴",
        "nw 3rd st": "북서 3번 스트리트",
        "nw 4th ave": "북서 4번 애비뉴",
        "nw 4th ct": "북서 4번 코트",
        "nw 4th st": "북서 4번 스트리트",
        "nw 5th st": "북서 5번 스트리트",
        "nw 6th ave": "북서 6번 애비뉴",
        "nw 6th st": "북서 6번 스트리트",
        "nw 7th ave": "북서 7번 애비뉴",
        "nw 7th st": "북서 7번 스트리트",
        "nw 8th ave": "북서 8번 애비뉴",
        "nw 8th pl": "북서 8번 플레이스",
        "nw 8th st": "북서 8번 스트리트",
        "nw 9th ave": "북서 9번 애비뉴",
        "nw 9th st": "북서 9번 스트리트",
        "observatory lake": "옵저버토리 호수",
        "ocala court": "오칼라 코트",
        "ocean bay apartments": "오션 베이 아파트",
        "ocean beach convenience": "오션 비치 편의점",
        "ocean beach convenience store": "오션 비치 편의점",
        "ocean beach dive school": "오션 비치 다이빙 학교",
        "ocean beach liquor": "오션 비치 주류점",
        "ocean beach offices": "오션 비치 사무실",
        "ocean beach pharmacy": "오션 비치 약국",
        "ocean beach road": "오션 비치 로드",
        "ocean beach sixth and harper": "오션 비치 식스 앤 하퍼",
        "ocean beach souvenirs and gifts": "오션 비치 기념품점",
        "ocean de pizza": "오션 드 피자",
        "ocean harmony condominium": "오션 하모니 콘도",
        "ocean sound rd": "오션 사운드 로드",
        "ocean view hotel": "오션 뷰 호텔",
        "ocean west": "오션 웨스트",
        "oceanside style": "오션사이드 스타일",
        "ockola way": "오콜라 웨이",
        "og sports": "OG 스포츠",
        "old fort rd": "올드 포트 로드",
        "old liberty pizzeria": "올드 리버티 피자리아",
        "old post rd": "올드 포스트 로드",
        "old slipway rd": "올드 슬립웨이 로드",
        "oldby island": "올드비 섬",
        "oldcross farm": "올드크로스 농장",
        "olde stogies": "올드 스토기스",
        "oleander blvd": "올리앤더 대로",
        "oleander bridge": "올리앤더 다리",
        "omega pkwy": "오메가 파크웨이",
        "one stop liquor": "원 스톱 주류점",
        "onyx salon": "오닉스 미용실",
        "oomph": "움프",
        "orange grove construction": "오렌지 그로브 건설",
        "orchard ave": "오처드 애비뉴",
        "orlov logistics": "오를로프 물류",
        "ormond island national coast guard": "오먼드 섬 해안경비대",
        "oyster point gas stop": "오이스터 포인트 주유소",
        "ozius hotel": "오지우스 호텔",
        "palladia ln": "팔라디아 레인",
        "palm deluxe motel": "팜 디럭스 모텔",
        "palm leaf cafe": "팜 리프 카페",
        "palmer fisheries": "파머 수산",
        "palmetto ave": "팔메토 애비뉴",
        "palmis liquor": "팔미스 주류점",
        "paper trail": "페이퍼 트레일",
        "paradise motel": "파라다이스 모텔",
        "paradise motel cafe": "파라다이스 모텔 카페",
        "paradise rv park and campground": "파라다이스 RV 공원 및 캠핑장",
        "paradise taxi": "파라다이스 택시",
        "paradise wines farm": "파라다이스 와인 농장",
        "paradiso apartments": "파라디소 아파트",
        "paradiso cir": "파라디소 서클",
        "parlor apartments": "팔러 아파트",
        "parlor no.13": "팔러 13호",
        "paterson fruit farm": "패터슨 과수원",
        "patrice legal services": "파트리스 법률 서비스",
        "paul fisher and sons seafood": "폴 피셔 앤 선즈 해산물점",
        "pawn and gun": "폰 앤 건",
        "pawn city": "폰 시티",
        "pawn stash": "폰 스태시",
        "pay 'n' spray": "페이 앤 스프레이",
        "payday loans": "급여 담보 대출점",
        "payday loans store": "급여일 대출점",
        "payline loans 24-7": "페이라인 론스 24-7",
        "peach palm dr": "피치 팜 드라이브",
        "peacock": "피콕",
        "peacock bay": "피콕 베이",
        "peacock bay ink": "피콕 베이 잉크",
        "peacock bay realty": "피콕 베이 부동산",
        "peacock studio": "피콕 스튜디오",
        "pearl house hair salon": "펄 하우스 미용실",
        "pedro's patch": "페드로스 패치",
        "peewees": "피위스",
        "pegassi residences north tower": "페가시 레지던스 북쪽 타워",
        "pegassi residences south tower": "페가시 레지던스 남쪽 타워",
        "pegasus": "페가수스",
        "pelican ln": "펠리컨 레인",
        "pelican pond": "펠리컨 연못",
        "pelican valley": "펠리컨 밸리",
        "pelican valley visitor center": "펠리컨 밸리 방문자 센터",
        "penmarch isle": "펜마치 섬",
        "penny bun st": "페니 번 스트리트",
        "penny haus": "페니 하우스",
        "pennywort st": "페니워트 스트리트",
        "perkins deli": "퍼킨스 델리",
        "permit keys": "퍼밋 키스",
        "persistence rd": "퍼시스턴스 로드",
        "pet pep veterinary": "펫 펩 동물병원",
        "peyton's scrapyard center": "페이튼스 폐품 처리장",
        "phil's ammunation": "필스 아뮤네이션",
        "phone zone": "폰 존",
        "pierson farm": "피어슨 농장",
        "pigeon plum rd": "피전 플럼 로드",
        "piker financial center": "파이커 금융 센터",
        "pine st": "파인 스트리트",
        "pitcher lounge": "피처 라운지",
        "pitcher rd": "피처 로드",
        "pitchpole rd": "피치폴 로드",
        "pith heads": "피스 헤즈",
        "pizza pete": "피자 피트",
        "pizza stop": "피자 스톱",
        "pizza this": "피자 디스",
        "plaza island motel": "플라자 아일랜드 모텔",
        "plus parking": "플러스 파킹",
        "podium sports": "포디엄 스포츠",
        "pollo diablo": "포요 디아블로",
        "pop up stockyard": "팝업 가축 집하장",
        "poppers convenience store": "파퍼스 편의점",
        "poppin' caps": "파핀 캡스",
        "port gellhorn police department": "포트 겔혼 경찰서",
        "port gellhorn town hall": "포트 겔혼 시청",
        "port gellhorn train station": "포트 겔혼 기차역",
        "port gellhorn water tower": "포트 겔혼 급수탑",
        "port vc tennis courts": "포트 VC 테니스장",
        "port vice city office building": "바이스 시티 항구 사무동",
        "port vice city terminal d and e": "바이스 시티 항구 D·E 터미널",
        "portside ln": "포트사이드 레인",
        "powderhouse rd": "파우더하우스 로드",
        "powell's construction and lumber supply": "파월스 건축 및 목재 용품점",
        "powells construction supply": "파월스 건축자재점",
        "powerstation rd": "파워스테이션 로드",
        "powr btms": "파워 바텀스",
        "prairie ct": "프레리 코트",
        "prestige firearms": "프레스티지 총기점",
        "prime ink tattoo": "프라임 잉크 타투",
        "promenade bistro": "프롬나드 비스트로",
        "prosperity st": "프로스페리티 스트리트",
        "psychic": "점술소",
        "psychic fortune teller": "심령 점술소",
        "public house": "퍼블릭 하우스",
        "pulling power dentistry": "풀링 파워 치과",
        "purkiss pool": "퍼키스 풀",
        "pusley ln": "퍼슬리 레인",
        "queen palm ave": "퀸 팜 애비뉴",
        "queen's cream": "퀸스 크림",
        "quick buck": "퀵 벅",
        "quick buck payday loans": "퀵 벅 페이데이 론",
        "quickscope": "퀵스코프",
        "radio tower": "무선 통신탑",
        "ramon's groceries": "라몬스 식료품점",
        "ravella dr": "라벨라 드라이브",
        "redlands farms": "레드랜즈 농장",
        "redshaw's gasoline": "레드쇼스 주유소",
        "reef st": "리프 스트리트",
        "reggie's family soul food": "레지스 패밀리 소울 푸드",
        "reservoir st": "레저보어 스트리트",
        "rialto cswy": "리알토 코즈웨이",
        "rialto islands": "리알토 제도",
        "rialto isle apartments": "리알토 아일 아파트",
        "richard barebone state park": "리처드 베어본 주립공원",
        "richardson hunting supplies": "리처드슨 사냥용품점",
        "richardson jewelry and diamonds": "리처드슨 귀금속 및 다이아몬드",
        "rickies tires co.": "리키스 타이어 회사",
        "rico huxley hotels": "리코 헉슬리 호텔",
        "rico's convenience store": "리코스 편의점",
        "ride and glide": "라이드 앤 글라이드",
        "rideout customs": "라이드아웃 커스텀",
        "righto cash and carry": "라이토 캐시 앤 캐리",
        "rimini mall": "리미니 몰",
        "ripe pick'ns farm": "라이프 피킨스 농장",
        "riquezas keys": "리케사스 키스",
        "riverbank": "리버뱅크",
        "riverbend rd": "리버벤드 로드",
        "rivo bridge": "리보 다리",
        "robinsons bakery": "로빈슨스 베이커리",
        "robusta coffee house": "로부스타 커피 하우스",
        "rockridge": "록리지",
        "rockridge blood center": "록리지 혈액 센터",
        "rockridge market": "록리지 마켓",
        "rococo rich": "로코코 리치",
        "rodger's ranch and shooting range": "로저스 목장 및 사격장",
        "ron gas station": "론 주유소",
        "ron oil": "론 오일",
        "ron oil convenience store": "론 오일 편의점",
        "rosita's cuban cafe": "로시타스 쿠바 카페",
        "roval jewelry": "로발 주얼리",
        "rushwood logging co.": "러시우드 벌목 회사",
        "rustler's grill": "러슬러스 그릴",
        "rusty hook": "러스티 훅",
        "rusty town": "러스티 타운",
        "rusty willis jr. hunting supplies": "러스티 윌리스 주니어 사냥용품점",
        "sabal cir": "사발 서클",
        "saber cargo and shipping": "세이버 화물 및 해운",
        "saber shipping distribution center": "세이버 해운 물류 센터",
        "safe hands commercial storage": "세이프 핸즈 상업용 보관소",
        "safespace": "세이프스페이스",
        "safia restaurant": "사피아 레스토랑",
        "sago palm construction": "사고 팜 건설",
        "sahara": "사하라",
        "sahara arena": "사하라 아레나",
        "sahara data center train station": "사하라 데이터 센터 기차역",
        "sahara network data center": "사하라 네트워크 데이터 센터",
        "saint attaway islands": "세인트 애터웨이 제도",
        "saint ink tattoo studio": "세인트 잉크 타투 스튜디오",
        "saint vitus medical center": "세인트 비투스 의료 센터",
        "sallow springs dr": "샐로 스프링스 드라이브",
        "salon belle": "살롱 벨",
        "salon perez": "살롱 페레스",
        "salton": "솔턴",
        "samuel's carpentry": "새뮤얼스 목공소",
        "sanders salvage": "샌더스 폐품 처리장",
        "sands of time assisted living": "샌즈 오브 타임 생활 지원 시설",
        "santiago ave": "산티아고 애비뉴",
        "sara's unisex salon": "사라스 남녀 공용 미용실",
        "sarena's bargain store": "사레나스 할인점",
        "sauerbrey's plumbing services and parts": "사워브리스 배관 서비스 및 부품",
        "saul's transmission specialists": "솔스 변속기 전문점",
        "sawyer's diving and salvage": "소이어스 잠수 및 인양",
        "schlott construction": "슐로트 건설",
        "scrap and salvage garage": "스크랩 앤 샐비지 차고",
        "scuttlebutt dr": "스커틀벗 드라이브",
        "se 1st ave": "남동 1번 애비뉴",
        "se 1st st": "남동 1번 스트리트",
        "se 2nd ave": "남동 2번 애비뉴",
        "se 2nd st": "남동 2번 스트리트",
        "se 3rd ave": "남동 3번 애비뉴",
        "se 3rd st": "남동 3번 스트리트",
        "sea brisket grill": "시 브리스킷 그릴",
        "seabell ave": "시벨 애비뉴",
        "seabreeze building supplies and hardware": "시브리즈 건축 자재 및 철물점",
        "seagrape ln": "시그레이프 레인",
        "seagull ln": "시걸 레인",
        "seaview blvd": "시뷰 대로",
        "seaview cir": "시뷰 서클",
        "seaview motel": "시뷰 모텔",
        "sequoia theater": "세쿼이아 극장",
        "serrano building supply": "세라노 건축자재점",
        "seville tower": "세비야 타워",
        "shady grove mall": "셰이디 그로브 몰",
        "sharktooth island": "샤크투스 섬",
        "shaw community hall": "쇼 커뮤니티 홀",
        "she's all that": "쉬즈 올 댓",
        "shiloh apartments": "샤일로 아파트",
        "ship shapes": "십 셰이프스",
        "shoeless keys": "슈리스 키스",
        "shore ct": "쇼어 코트",
        "shore dr": "쇼어 드라이브",
        "shorebeach rd": "쇼어비치 로드",
        "shorefront": "쇼어프런트",
        "shorefront ave": "쇼어프런트 애비뉴",
        "shorefront hq": "쇼어프런트 본사",
        "shoreline dr": "쇼어라인 드라이브",
        "shoreline market": "쇼어라인 마켓",
        "shoreman shipbuilding and boatyard": "쇼어맨 조선소 및 보트 야드",
        "shrimp and save": "쉬림프 앤 세이브",
        "simply sound": "심플리 사운드",
        "sinfrontera national bank": "신프론테라 국립은행",
        "sipster": "십스터",
        "skorpen brothers recycling": "스코르펜 브라더스 재활용 센터",
        "sky lake": "스카이 호수",
        "sky veranda motel": "스카이 베란다 모텔",
        "slab": "슬랩",
        "slator towing inc": "슬레이터 견인 회사",
        "slinger": "슬링어",
        "sloppy molly's dockyard oysters": "슬로피 몰리스 부두 굴 요리점",
        "smoke records": "스모크 레코즈",
        "smoke shop": "흡연용품점",
        "snack mart": "스낵 마트",
        "sorrel rd": "소렐 로드",
        "soul station restaurant": "소울 스테이션 레스토랑",
        "sound 4 sound recording studio": "사운드 포 사운드 녹음 스튜디오",
        "south canal st": "남부 커낼 스트리트",
        "south cunningham dr": "남부 커닝햄 드라이브",
        "south leonida boxing gym": "사우스 리오나이다 복싱 체육관",
        "south ocean way": "사우스 오션 웨이",
        "south shore tower": "사우스 쇼어 타워",
        "south vice ave": "남부 바이스 애비뉴",
        "south vice avenue bridge": "사우스 바이스 애비뉴 다리",
        "southside": "사우스사이드",
        "southside ubermacht dealers": "사우스사이드 우베르막트 대리점",
        "southwind": "사우스윈드",
        "spire theatre": "스파이어 극장",
        "spirea ln": "스피레아 레인",
        "spoonbill ln": "스푼빌 레인",
        "spruce ln": "스프루스 레인",
        "starfish island": "스타피시 섬",
        "starfish island water tower": "스타피시 섬 급수탑",
        "starlet motel": "스탈릿 모텔",
        "state gallery": "스테이트 갤러리",
        "status auto imports": "스테이터스 자동차 수입점",
        "steven strachan construction": "스티븐 스트라칸 건설",
        "still life": "스틸 라이프",
        "stock 305": "스톡 305",
        "stockyard": "스톡야드",
        "stockyard hotrods": "스톡야드 핫로드",
        "stockyard smoke shop": "스톡야드 담배 가게",
        "stone gallery": "스톤 갤러리",
        "stone hills sawmill": "스톤 힐스 제재소",
        "style salon": "스타일 살롱",
        "suburban": "서브어반",
        "sugar insurance": "슈거 보험",
        "sunbelt hwy": "선벨트 고속도로",
        "sunrise premium autos": "선라이즈 프리미엄 오토",
        "sunrise rv park": "선라이즈 RV 공원",
        "sunset dr": "선셋 드라이브",
        "superior auto parts": "슈피리어 자동차 부품점",
        "superprecios market": "수페르프레시오스 마켓",
        "surf club": "서프 클럽",
        "surfside dr": "서프사이드 드라이브",
        "sw 10th ave": "남서 10번 애비뉴",
        "sw 10th st": "남서 10번 스트리트",
        "sw 11th st": "남서 11번 스트리트",
        "sw 11th way": "남서 11번 웨이",
        "sw 12th ave": "남서 12번 애비뉴",
        "sw 12th st": "남서 12번 스트리트",
        "sw 13th ave": "남서 13번 애비뉴",
        "sw 13th st": "남서 13번 스트리트",
        "sw 16th st": "남서 16번 스트리트",
        "sw 17th st": "남서 17번 스트리트",
        "sw 19th st": "남서 19번 스트리트",
        "sw 1st ave": "남서 1번 애비뉴",
        "sw 1st st": "남서 1번 스트리트",
        "sw 2nd st": "남서 2번 스트리트",
        "sw 3rd ave": "남서 3번 애비뉴",
        "sw 3rd ct": "남서 3번 코트",
        "sw 3rd st": "남서 3번 스트리트",
        "sw 4th ave": "남서 4번 애비뉴",
        "sw 4th st": "남서 4번 스트리트",
        "sw 5th ave": "남서 5번 애비뉴",
        "sw 5th st": "남서 5번 스트리트",
        "sw 6th ave": "남서 6번 애비뉴",
        "sw 6th st": "남서 6번 스트리트",
        "sw 7th ave": "남서 7번 애비뉴",
        "sw 7th st": "남서 7번 스트리트",
        "sw 8th ave": "남서 8번 애비뉴",
        "sw 8th st": "남서 8번 스트리트",
        "sw 9th ave": "남서 9번 애비뉴",
        "sw 9th st": "남서 9번 스트리트",
        "swamp cabbage rd": "스왐프 캐비지 로드",
        "sweet taylor farm": "스위트 테일러 농장",
        "sweetbay inn": "스위트베이 인",
        "sweetbay rd": "스위트베이 로드",
        "switchback point": "스위치백 포인트",
        "sycamore ave": "시커모어 애비뉴",
        "taco bomb": "타코 밤",
        "taco jonudo": "타코 호누도",
        "tactical outlet guns": "택티컬 아울렛 총기점",
        "tallaloko gas station": "탈랄로코 주유소",
        "tallaloko lake rd": "탈랄로코 호수 로드",
        "tallaloko lakeside resort": "탈랄로코 레이크사이드 리조트",
        "tallaloko lumber co.": "탈랄로코 목재 회사",
        "tanglewood ln": "탱글우드 레인",
        "tasty temaki": "테이스티 테마키",
        "tech point": "테크 포인트",
        "tequesta": "테퀘스타",
        "tequesta bridge": "테퀘스타 다리",
        "tequesta east": "테퀘스타 동부",
        "tequesta guns and ammo": "테퀘스타 총기 및 탄약점",
        "tequesta on the water": "테퀘스타 온 더 워터",
        "tequesta retreat": "테퀘스타 리트리트",
        "tequesta retreat hut": "테퀘스타 리트리트 오두막",
        "tequesta retreat hut 02": "테퀘스타 리트리트 오두막 02",
        "tequesta tides hotel and spa": "테퀘스타 타이즈 호텔 앤 스파",
        "terrapin rd": "테라핀 로드",
        "the all american thrift store": "디 올 아메리칸 중고품점",
        "the alvaro": "더 알바로",
        "the anderson": "더 앤더슨",
        "the atoll": "더 아톨",
        "the baker's rack": "더 베이커스 랙",
        "the band stand": "야외 공연대",
        "the beach shelter": "해변 쉼터",
        "the bloom farm": "더 블룸 농장",
        "the blue moon": "더 블루 문",
        "the boardwalk": "해안 산책로",
        "the borough": "더 버러",
        "the break inn": "더 브레이크 인",
        "the cheeky mutineer": "더 치키 뮤티니어",
        "the cheeky mutineer music stand": "더 치키 뮤티니어 음악 판매대",
        "the cherry popper": "더 체리 파퍼",
        "the chomp stop": "더 촘프 스톱",
        "the communal pool area": "공용 수영장 구역",
        "the derelict buildings": "방치된 건물들",
        "the emerald": "더 에메랄드",
        "the fence hotel": "더 펜스 호텔",
        "the fitz-gerald": "더 피츠제럴드",
        "the flying fish cafe": "더 플라잉 피시 카페",
        "the forested area": "숲 지역",
        "the golden sands": "더 골든 샌즈",
        "the grace community": "더 그레이스 커뮤니티",
        "the harbor gallery": "더 하버 갤러리",
        "the harrelson building": "더 해럴슨 빌딩",
        "the harvest community center": "더 하베스트 커뮤니티 센터",
        "the haymarket at ocean beach": "오션 비치 헤이마켓",
        "the hen coop shed": "닭장",
        "the high life hotel": "더 하이 라이프 호텔",
        "the hog house": "더 호그 하우스",
        "the industrial dock": "산업용 부두",
        "the industrial storage site": "산업용 보관 시설",
        "the inked mermaid": "더 잉크드 머메이드",
        "the jamaica ivory towers": "더 자메이카 아이보리 타워스",
        "the kayak rental area": "카약 대여 구역",
        "the key factory": "더 키 팩토리",
        "the kimberley hotel": "더 킴벌리 호텔",
        "the leonida brewing company": "리오나이다 양조 회사",
        "the little downtown bakery": "더 리틀 다운타운 베이커리",
        "the lost mines of wonder island souvenir store": "더 로스트 마인스 오브 원더 아일랜드 기념품점",
        "the park seafood bar": "더 파크 해산물 바",
        "the pier hotel": "더 피어 호텔",
        "the place": "더 플레이스",
        "the public park": "공원",
        "the quarry lake": "채석장 호수",
        "the raceway garage": "경주로 차고",
        "the radio tower": "라디오 송신탑",
        "the rusty anchor": "더 러스티 앵커",
        "the shore club": "더 쇼어 클럽",
        "the siren's chest": "더 사이렌스 체스트",
        "the stockyard gallery": "더 스톡야드 갤러리",
        "the sumerian": "더 수메리안",
        "the sweetie pie cafe": "더 스위티 파이 카페",
        "the thirsty wolf": "더 서스티 울프",
        "the tower": "타워",
        "the train station in ambrosia": "앰브로시아 기차역",
        "the vault": "볼트",
        "the wash haus": "더 워시 하우스",
        "the white clam seafood diner": "더 화이트 클램 해산물 식당",
        "the wonder whale": "더 원더 웨일",
        "this that": "디스 댓",
        "thompason ct": "톰파슨 코트",
        "thompson ave": "톰슨 애비뉴",
        "thompson ct": "톰슨 코트",
        "thorpe adventures": "소프 어드벤처스",
        "three needles recreation area": "스리 니들스 휴양지",
        "three sheets liquor": "스리 시츠 주류점",
        "three toe lake": "스리 토 호수",
        "thrillbilly mud club": "스릴빌리 머드 클럽",
        "tidal ave": "타이달 애비뉴",
        "timeless peculiars": "타임리스 피큘리어스",
        "tipsy palms beach bar": "팁시 팜스 비치 바",
        "torreri bread": "토레리 브레드",
        "tortoise lake": "토터스 호수",
        "traders union industrial supplies": "트레이더스 유니언 산업용품점",
        "trailings conveyor tunnel": "트레일링스 컨베이어 터널",
        "transport security services": "트랜스포트 시큐리티 서비스",
        "trawls deep": "트롤스 딥",
        "tropical tan": "트로피컬 탠",
        "tropical thrift": "트로피컬 중고품점",
        "tropik haze": "트로픽 헤이즈",
        "trotman's supermarket": "트롯먼스 슈퍼마켓",
        "tubbs pl": "텁스 플레이스",
        "tureaud block company": "튜로 블록 회사",
        "twa ponya tattoo": "트와 포냐 타투",
        "u.s. national mail service": "미국 우편 서비스",
        "uncle jack's liquor": "엉클 잭스 주류점",
        "union rd": "유니언 로드",
        "urban legendz": "어반 레전즈",
        "valdemar": "발데마르",
        "valdemar on the river": "발데마르 온 더 리버",
        "valenten's cuban cuisine": "발렌텐스 쿠바 요리 전문점",
        "valentin's cuban cuisine": "발렌틴스 쿠바 요리점",
        "valentine dr": "밸런타인 드라이브",
        "vargo's gas": "바르고스 주유소",
        "vargo's gas station": "바르고스 주유소",
        "vc customs": "VC 커스텀",
        "vc gifts": "VC 선물 가게",
        "vc international airport": "바이스 시티 국제공항",
        "vela rota dr": "벨라 로타 드라이브",
        "velo fino dr": "벨로 피노 드라이브",
        "velvet palm executive motel": "벨벳 팜 이그제큐티브 모텔",
        "venus fitness": "비너스 피트니스",
        "versal marine": "버설 마린",
        "vespucci blvd": "베스푸치 대로",
        "vespucci island": "베스푸치 섬",
        "vetiver minimarket": "베티버 미니마켓",
        "vice animal rescue thrift store": "바이스 동물 구조 자선 중고품점",
        "vice beach fire department": "바이스 비치 소방서",
        "vice beach ocean rescue": "바이스 비치 해양 구조대",
        "vice beach police department": "바이스 비치 경찰서",
        "vice beach police headquarters": "바이스 비치 경찰 본부",
        "vice city arts center": "바이스 시티 예술 센터",
        "vice city boat storage and maintenance facility repair garage": "바이스 시티 선박 보관 및 정비 시설 수리 차고",
        "vice city boat storage facilities": "바이스 시티 보트 보관 시설",
        "vice city casino": "바이스 시티 카지노",
        "vice city courthouse": "바이스 시티 법원",
        "vice city firearms": "바이스 시티 총포상",
        "vice city global boatyard": "바이스 시티 글로벌 조선소",
        "vice city gun and pawn": "바이스 시티 총포 및 전당포",
        "vice city hall": "바이스 시티 시청",
        "vice city hospital": "바이스 시티 병원",
        "vice city international airport": "바이스 시티 국제공항",
        "vice city manatees fleeca field stadium": "바이스 시티 매너티스 플리카 필드 경기장",
        "vice city metro lic office": "바이스 시티 지하철 LIC 사무소",
        "vice city oceanarium": "바이스 시티 해양수족관",
        "vice city pawn": "바이스 시티 전당포",
        "vice city police department": "바이스 시티 경찰서",
        "vice city shopping plaza": "바이스 시티 쇼핑 플라자",
        "vice civic center": "바이스 시민 센터",
        "vice civic center metro station": "바이스 시민센터 지하철역",
        "vice dale county fire rescue station no.35": "바이스데일 카운티 35번 소방 구조대",
        "vice dale police department": "바이스데일 경찰서",
        "vice dock": "바이스 부두",
        "vice electronics": "바이스 일렉트로닉스",
        "vice gifts": "바이스 기념품점",
        "vice ink tattoos": "바이스 잉크 타투",
        "vice museum of art": "바이스 미술관",
        "vice museum of arts and design": "바이스 미술 디자인 박물관",
        "vice seven condominiums": "바이스 세븐 콘도",
        "vice seven condominiums gym": "바이스 세븐 콘도 체육관",
        "vice theater": "바이스 극장",
        "vice towers": "바이스 타워스",
        "vice vinyl": "바이스 바이닐",
        "vice-dale county": "바이스데일 카운티",
        "vice-dale fire department": "바이스데일 소방서",
        "vice-dale fire-rescue station 65": "바이스데일 65번 소방구조대",
        "vice-dale health clinic": "바이스데일 진료소",
        "vice-dale police port authority": "바이스데일 경찰 항만청",
        "vice-dale waste water treatment plant": "바이스데일 폐수 처리장",
        "vice-dale water and sewage department": "바이스데일 상하수도국",
        "vice-dale water and sewage plant": "바이스데일 상하수도 처리장",
        "vice-dale water pollution control plant": "바이스데일 수질오염 처리 시설",
        "vice-dale water treatment facility": "바이스데일 수처리 시설",
        "vickery dr": "비커리 드라이브",
        "victor's autocare": "빅터스 자동차 정비소",
        "victoria lee jeweler": "빅토리아 리 귀금속점",
        "vine st": "바인 스트리트",
        "vinewood beach": "바인우드 비치",
        "vineyard dr": "빈야드 드라이브",
        "vinnie's towing garage": "비니스 견인 차고",
        "viola st": "비올라 스트리트",
        "vista al mar apartments": "비스타 알 마르 아파트",
        "vivi's vegan deli and bakery": "비비스 비건 델리 및 베이커리",
        "volcano coffee co.": "볼케이노 커피 회사",
        "voodoo tiki": "부두 티키",
        "vortex and percy's general store": "보텍스 앤 퍼시스 잡화점",
        "voyages shipping": "보야지스 해운",
        "walker livestock farm": "워커 축산 농장",
        "waning creek": "웨이닝 크리크",
        "waning sands": "웨이닝 샌즈",
        "waning sands police department": "웨이닝 샌즈 경찰서",
        "waning sands wetlands": "웨이닝 샌즈 습지",
        "wash house": "워시 하우스",
        "washburn ave": "워시번 애비뉴",
        "washed ashore souvenirs": "워시드 어쇼어 기념품점",
        "washington beach": "워싱턴 비치",
        "washington island": "워싱턴 섬",
        "waste transfer services landfill and recycling": "웨이스트 트랜스퍼 서비스 매립 및 재활용 시설",
        "wasteland off-road": "웨이스트랜드 오프로드",
        "water treatment plant warehouses": "수처리장 창고",
        "waterfront suites": "워터프런트 스위트",
        "waterside bistro": "워터사이드 비스트로",
        "waterway coastal supply": "워터웨이 해안 용품점",
        "watkins auto parts": "왓킨스 자동차 부품점",
        "watkins park": "왓킨스 공원",
        "watson bay": "왓슨 베이",
        "watson bay antiques": "왓슨 베이 골동품점",
        "watson bay community bank": "왓슨 베이 지역은행",
        "watson bay emporium": "왓슨 베이 엠포리엄",
        "watson bay fishing charters": "왓슨 베이 낚시 선박 대여",
        "watson bay motel": "왓슨 베이 모텔",
        "watson bay police department": "왓슨 베이 경찰서",
        "watson bay tattoo": "왓슨 베이 타투",
        "watson bay visitor center": "왓슨 베이 방문자 센터",
        "watson bay water tower": "왓슨 베이 급수탑",
        "watson marina boat repairs": "왓슨 마리나 보트 정비소",
        "watson rentals vehicle hire": "왓슨 렌털 차량 대여점",
        "wave and beauty spa": "웨이브 앤 뷰티 스파",
        "wave surgeon": "웨이브 서전",
        "waves": "웨이브스",
        "waxman island": "왁스먼 섬",
        "we have shoes": "위 해브 슈즈",
        "wells rosa": "웰스 로사",
        "west buckley dr": "서부 버클리 드라이브",
        "west mall dr": "서부 몰 드라이브",
        "west mariana ave": "서부 마리아나 애비뉴",
        "west royale st": "서부 로얄 스트리트",
        "westbrook dr": "웨스트브룩 드라이브",
        "westview motors": "웨스트뷰 모터스",
        "wheeler apartments": "휠러 아파트",
        "whisler motorsport": "휘슬러 모터스포츠",
        "white sand jewelry pawn shop": "화이트 샌드 귀금속 전당포",
        "wholesale furniture outlet": "가구 도매점",
        "willie's service center": "윌리스 정비 센터",
        "willow ave": "윌로 애비뉴",
        "woodhatch": "우드해치",
        "wyman's auto salvage": "와이먼스 자동차 폐차장",
        "x hotel": "X 호텔",
        "xero car wash": "제로 세차장",
        "xero convenience store": "제로 편의점",
        "xero draper refinery": "제로 드레이퍼 정유소",
        "xero food mart": "제로 푸드 마트",
        "xero gas": "제로 주유소",
        "xero gas refinery": "제로 정유소",
        "xero gas station": "제로 주유소",
        "xyz market": "XYZ 마켓",
        "y hotel": "Y 호텔",
        "yacht association": "요트 협회",
        "yacht repairs": "요트 정비소",
        "yucatan ct": "유카탄 코트",
        "yuma taco": "유마 타코",
        "zak's liquor": "잭스 주류점",
        "zekes gadgets": "지크스 전자기기점",
        "zenith": "제니스",
        "zenon's pawn shop": "제논스 전당포",
        "zephyr islands": "제퍼 제도",
        "ziggy's auto body shop": "지기스 자동차 차체 정비소"
    },
    "vehicle": {
        "albany buccaneer": "알바니 버커니어",
        "albany cavalcade": "알바니 카발케이드",
        "albany devanity": "알바니 디베니티",
        "albany emperor": "알바니 엠페러",
        "albany hermes": "알바니 헤르메스",
        "albany manana": "알바니 마나나",
        "albany primo": "알바니 프리모",
        "albany vstr": "알바니 V-STR",
        "annis elegy": "아니스 엘레지",
        "annis hellion": "아니스 헬리온",
        "ascot paragon": "애스콧 파라곤",
        "benefactor dubsta": "베네팩터 덥스타",
        "benefactor schafter": "베네팩터 샤프터",
        "benefactor schutzen": "베네팩터 슈첸",
        "benefactor spritz": "베네팩터 스피리츠",
        "benefactor xls": "베네팩터 XLS",
        "bf allander": "BF 올랜더",
        "bf arcturus": "BF 아크투루스",
        "bf bandito": "BF 밴디토",
        "bf greta": "BF 그레타",
        "bf injection": "BF 인젝션",
        "bravado banshee": "브라바도 밴시",
        "bravado bison": "브라바도 바이슨",
        "bravado bison 1800": "브라바도 바이슨 1800",
        "bravado bison 3800": "브라바도 바이슨 3800",
        "bravado bison 900": "브라바도 바이슨 900",
        "bravado bogan": "브라바도 보건",
        "bravado buffalo": "브라바도 버팔로",
        "bravado dorado": "브라바도 도라도",
        "bravado gauntlet": "브라바도 건틀렛",
        "bravado gresley xt": "브라바도 그레즐리 XT",
        "bravado minivan": "브라바도 미니밴",
        "bravado youga": "브라바도 요우가",
        "bravado youga xl": "브라바도 요우가 XL",
        "buckingham jubilee": "버킹엄 주빌리",
        "buckingham windsor": "버킹엄 윈저",
        "canis crawler": "카니스 크롤러",
        "canis kamacho": "카니스 카마초",
        "canis mesa": "카니스 메사",
        "classique stallion": "클라시크 스탈리온",
        "coil": "코일",
        "coil raiden": "코일 라이덴",
        "declasse akane": "디클라스 아카네",
        "declasse bobcat xl": "디클라스 밥캣 XL",
        "declasse burrito": "디클라스 부리토",
        "declasse declasse 500": "디클라스 디클라스 500",
        "declasse granger 3600 lx": "디클라스 그레인저 3600LX",
        "declasse impaler": "디클라스 임페일러",
        "declasse mamba gt": "디클라스 맘바 GT",
        "declasse merit lx": "디클라스 메리트 LX",
        "declasse parkland": "디클라스 파크랜드",
        "declasse picador": "디클라스 피카도르",
        "declasse rancher": "디클라스 랜처",
        "declasse tulip": "디클라스 튤립",
        "declasse vamos": "디클라스 바모스",
        "declasse vigero": "디클라스 비게로",
        "declasse walton": "디클라스 왈튼",
        "declasse yosemite": "디클라스 요세미티",
        "declasse yosemite 1500": "디클라스 요세미티 1500",
        "dinka blista": "딩카 블리스타",
        "dinka chavos xs": "딩카 차보스 XS",
        "dinka sugoi": "딩카 스고이",
        "dundreary chino": "던드레리 치노",
        "dundreary landstalker": "던드레리 랜드스토커",
        "emperor sultan": "엠페러 술탄",
        "emperor vectre": "엠페러 벡터",
        "fathom fr36": "파톰 FR36",
        "gallivanter baller": "갈리밴터 볼러",
        "granforma zorrusso": "그랑포르마 조러쏘",
        "grotti carbonizzare": "그로티 카르보니자르",
        "grotti cheetah": "그로티 치타",
        "grotti itali rsx": "그로티 이탈리 RSX",
        "imponte phoenix": "임폰테 피닉스",
        "imponte ruiner": "임폰테 루이너",
        "invetero coquette": "인베테로 코켓",
        "karin asterope": "캐런 아스트로프",
        "karin contender": "캐런 컨텐더",
        "karin feroci": "캐런 페로시",
        "karin futo": "캐런 후토",
        "karin intruder": "캐런 인트루더",
        "karin rebel": "캐런 레블",
        "karin vivante": "캐런 비반테",
        "kit car": "조립식 차량",
        "maibatsu penumbra": "마이바츠 페넘브라",
        "maibatsu penumbra ff": "마이바츠 페넘브라 FF",
        "mer-can outlaw": "머캔 아웃로",
        "obey animus": "오베이 애니머스",
        "obey drafter": "오베이 드래프터",
        "obey tailgater": "오베이 테일게이터",
        "ocelot jugular": "오셀럿 저귤라",
        "pegassi infernus": "페가시 인퍼너스",
        "pegassi tempesta": "페가시 템페스타",
        "pegassi toros": "페가시 토로스",
        "pegassi vitello": "페가시 비텔로",
        "pfister astron": "피스터 아스트론",
        "pfister comet": "피스터 코메트",
        "pfister growler": "피스터 그라울러",
        "pfister neon": "피스터 네온",
        "piccia furia": "피치아 퓨리아",
        "progen emerus": "프로젠 에메루스",
        "schyster deviant": "샤이스터 디비언트",
        "schyster pmp 700": "샤이스터 PMP 700",
        "schyster woodland": "샤이스터 우드랜드",
        "sirius sungrazer": "시리우스 선그레이저",
        "sirius transgressor": "시리우스 트랜스그레서",
        "truffade thrax": "트루페이드 트랙스",
        "ubermacht apoc": "우베르막트 APOC",
        "ubermacht cypher": "우베르막트 사이퍼",
        "ubermacht reblagts": "우베르막트 레블라 GTS",
        "ubermacht sentinel": "우베르막트 센티넬",
        "vapid": "바피드",
        "vapid aleutian": "바피드 알류샨",
        "vapid caracara": "바피드 카라카라",
        "vapid dominator": "바피드 도미네이터",
        "vapid dominator buggy": "바피드 도미네이터 버기",
        "vapid dominator classic": "바피드 도미네이터 클래식",
        "vapid ganado": "바피드 가나도",
        "vapid hustler": "바피드 허슬러",
        "vapid lowline": "바피드 로우라인",
        "vapid marshall": "바피드 마셜",
        "vapid montagne": "바피드 몽타뉴",
        "vapid montagne xl": "바피드 몽타뉴 XL",
        "vapid reclaimer": "바피드 리클레이머",
        "vapid reclaimer classic": "바피드 리클레이머 클래식",
        "vapid riata": "바피드 리아타",
        "vapid riata classic": "바피드 리아타 클래식",
        "vapid rumpo": "바피드 럼포",
        "vapid sandking xt": "바피드 샌드킹 XT",
        "vapid shifter": "바피드 시프터",
        "vapid slamvan": "바피드 슬램밴",
        "vapid speedo": "바피드 스피도",
        "vapid stanier": "바피드 스태니어",
        "vapid stanier g2": "바피드 스태니어 G2",
        "willard": "윌라드",
        "willard grouse": "윌라드 그라우스",
        "willard lasso": "윌라드 라소",
        "pfister": "피스터",
        "pegassi": "페가시",
        "pegasus": "페가수스"
    }
})
    // Pass 04: conservative additional display aliases; unknown tokens remain unchanged.
    readonly property var koExtraTerms: ({
    "appearance": {
        "black hair": "검은 머리",
        "黑发": "검은 머리",
        "黑色头发": "검은 머리",
        "brown hair": "갈색 머리",
        "棕发": "갈색 머리",
        "棕色头发": "갈색 머리",
        "blond hair": "금발",
        "blonde hair": "금발",
        "金发": "금발",
        "金色头发": "금발",
        "red hair": "붉은 머리",
        "红发": "붉은 머리",
        "红色头发": "붉은 머리",
        "gray hair": "회색 머리",
        "grey hair": "회색 머리",
        "灰白头发": "회색 머리",
        "white hair": "흰 머리",
        "白发": "흰 머리",
        "shaved head": "삭발",
        "剃光头": "삭발",
        "straight hair": "곧은 머리",
        "直发": "곧은 머리",
        "wavy hair": "웨이브 머리",
        "波浪发": "웨이브 머리",
        "ponytail": "포니테일",
        "马尾": "포니테일",
        "mustache": "콧수염",
        "moustache": "콧수염",
        "八字胡": "콧수염",
        "goatee": "턱수염",
        "山羊胡": "턱수염",
        "stubble": "수염 자국",
        "胡茬": "수염 자국",
        "average build": "보통 체형",
        "中等身材": "보통 체형",
        "stocky build": "건장한 체형",
        "壮实": "건장한 체형",
        "medium height": "중간 키",
        "中等身高": "중간 키",
        "tattooed": "문신 있음",
        "有纹身": "문신 있음",
        "facial scar": "얼굴에 흉터",
        "面部疤痕": "얼굴에 흉터",
        "arm tattoo": "팔에 문신",
        "手臂纹身": "팔에 문신",
        "neck tattoo": "목에 문신",
        "颈部纹身": "목에 문신",
        "tall male": "키 큰 남성",
        "tall man": "키 큰 남성",
        "高个子男性": "키 큰 남성",
        "高个男子": "키 큰 남성",
        "tall female": "키 큰 여성",
        "tall woman": "키 큰 여성",
        "高个子女性": "키 큰 여성",
        "slim male": "마른 남성",
        "瘦男子": "마른 남성",
        "slim female": "마른 여성",
        "瘦女子": "마른 여성"
    },
    "clothing": {
        "long-sleeve shirt": "긴팔 셔츠",
        "long sleeve shirt": "긴팔 셔츠",
        "长袖衬衫": "긴팔 셔츠",
        "short-sleeve shirt": "반팔 셔츠",
        "short sleeve shirt": "반팔 셔츠",
        "短袖衬衫": "반팔 셔츠",
        "sleeveless shirt": "민소매 셔츠",
        "无袖衬衫": "민소매 셔츠",
        "leather jacket": "가죽 재킷",
        "皮夹克": "가죽 재킷",
        "denim jacket": "데님 재킷",
        "牛仔夹克": "데님 재킷",
        "cargo pants": "카고 바지",
        "工装裤": "카고 바지",
        "track pants": "트레이닝 바지",
        "运动裤": "트레이닝 바지",
        "striped shirt": "줄무늬 셔츠",
        "条纹衬衫": "줄무늬 셔츠",
        "plaid shirt": "체크 셔츠",
        "格子衬衫": "체크 셔츠",
        "body armor": "방탄조끼",
        "bulletproof vest": "방탄조끼",
        "防弹衣": "방탄조끼",
        "防弹背心": "방탄조끼",
        "hooded jacket": "후드 재킷",
        "连帽夹克": "후드 재킷",
        "overalls": "작업복",
        "工装连体服": "작업복"
    },
    "status": {
        "警员目视": "경찰관 목격",
        "officer sighting": "경찰관 목격",
        "目击来电": "목격 신고",
        "witness report": "목격 신고",
        "监控录像": "CCTV 영상",
        "cctv footage": "CCTV 영상",
        "已恢复目视": "용의자 재발견",
        "visual regained": "용의자 재발견",
        "visual confirmed": "용의자 발견",
        "lost visual": "용의자 놓침",
        "report received": "신고 접수",
        "区域警戒 · 特征已知": "지역 경계 · 인상착의 확보",
        "区域警戒 · 特征未知": "지역 경계 · 인상착의 미확인",
        "各单位撤回": "전 병력 철수",
        "all units withdrawn": "전 병력 철수",
        "搜索通报": "수색 상황",
        "search ongoing": "수색 계속",
        "search ordered": "수색 지시",
        "stand down ordered": "철수 지시",
        "信号丢失（旧通报）": "신호 끊김 (이전 보고)",
        "信号恢复（旧通报）": "신호 복구 (이전 보고)",
        "追踪信号（旧通报）": "추적 신호 (이전 보고)",
        "tracker signal lost": "추적 신호 끊김",
        "tracker signal restored": "추적 신호 복구",
        "tracker signal normal": "추적 신호 정상",
        "正在响应": "출동 중",
        "responding": "출동 중",
        "未激活": "미활성",
        "inactive": "미활성",
        "identity confirmed": "신원 확인",
        "multiple suspects": "다수 용의자",
        "suspects split": "용의자 분산 이동",
        "armed": "무장",
        "持有武器": "무장",
        "携带武器": "무장",
        "possibly armed": "무장 의심",
        "疑似持有武器": "무장 의심",
        "armed with a firearm": "총기 소지",
        "持有枪械": "총기 소지",
        "持枪": "총기 소지",
        "possibly armed with a firearm": "총기 소지 의심",
        "疑似持枪": "총기 소지 의심",
        "weapon status unknown": "무장 여부 미확인",
        "武装情况不明": "무장 여부 미확인",
        "air support": "공중 지원",
        "tactical unit": "전술 병력",
        "roadblock": "도로 차단",
        "路障待部署": "도로 차단 대기",
        "路障已设置": "도로 차단 완료"
    }
})
    // HUD hotfix: exact generic aliases; no changes to input facts or subtitle DBs.
    readonly property var koHudAliases: ({
    "status": {
        "武装嫌犯": "무장 용의자",
        "嫌犯武装": "무장 용의자",
        "武裝嫌犯": "무장 용의자",
        "嫌犯武裝": "무장 용의자",
        "持械嫌犯": "무장 용의자",
        "嫌犯持械": "무장 용의자",
        "未武装嫌犯": "비무장 용의자",
        "未武裝嫌犯": "비무장 용의자",
        "疑似武装嫌犯": "무장 의심 용의자",
        "疑似武裝嫌犯": "무장 의심 용의자",
        "武装嫌疑人": "무장 용의자",
        "嫌疑人武装": "무장 용의자",
        "武裝嫌疑人": "무장 용의자",
        "嫌疑人武裝": "무장 용의자",
        "持械嫌疑人": "무장 용의자",
        "嫌疑人持械": "무장 용의자",
        "未武装嫌疑人": "비무장 용의자",
        "未武裝嫌疑人": "비무장 용의자",
        "疑似武装嫌疑人": "무장 의심 용의자",
        "疑似武裝嫌疑人": "무장 의심 용의자",
        "武装嫌疑犯": "무장 용의자",
        "嫌疑犯武装": "무장 용의자",
        "武裝嫌疑犯": "무장 용의자",
        "嫌疑犯武裝": "무장 용의자",
        "持械嫌疑犯": "무장 용의자",
        "嫌疑犯持械": "무장 용의자",
        "未武装嫌疑犯": "비무장 용의자",
        "未武裝嫌疑犯": "비무장 용의자",
        "疑似武装嫌疑犯": "무장 의심 용의자",
        "疑似武裝嫌疑犯": "무장 의심 용의자",
        "武装犯罪嫌疑人": "무장 용의자",
        "犯罪嫌疑人武装": "무장 용의자",
        "武裝犯罪嫌疑人": "무장 용의자",
        "犯罪嫌疑人武裝": "무장 용의자",
        "持械犯罪嫌疑人": "무장 용의자",
        "犯罪嫌疑人持械": "무장 용의자",
        "未武装犯罪嫌疑人": "비무장 용의자",
        "未武裝犯罪嫌疑人": "비무장 용의자",
        "疑似武装犯罪嫌疑人": "무장 의심 용의자",
        "疑似武裝犯罪嫌疑人": "무장 의심 용의자",
        "武装疑犯": "무장 용의자",
        "疑犯武装": "무장 용의자",
        "武裝疑犯": "무장 용의자",
        "疑犯武裝": "무장 용의자",
        "持械疑犯": "무장 용의자",
        "疑犯持械": "무장 용의자",
        "未武装疑犯": "비무장 용의자",
        "未武裝疑犯": "비무장 용의자",
        "疑似武装疑犯": "무장 의심 용의자",
        "疑似武裝疑犯": "무장 의심 용의자",
        "可能携带武器": "무기 소지 가능성",
        "可能攜帶武器": "무기 소지 가능성",
        "可能持有武器": "무기 소지 가능성",
        "可能持武器": "무기 소지 가능성",
        "可能携带枪支": "총기 소지 가능성",
        "可能攜帶槍枝": "총기 소지 가능성",
        "可能持枪": "총기 소지 가능성",
        "可能持槍": "총기 소지 가능성",
        "疑似携带武器": "무기 소지 의심",
        "疑似攜帶武器": "무기 소지 의심",
        "possibly carrying a weapon": "무기 소지 가능성",
        "may be armed": "무기 소지 가능성",
        "未携带武器": "비무장",
        "未攜帶武器": "비무장",
        "嫌犯": "용의자",
        "嫌疑人": "용의자",
        "嫌疑犯": "용의자",
        "疑犯": "용의자",
        "嫌犯人数": "용의자 인원",
        "嫌犯人數": "용의자 인원",
        "多名嫌疑人": "다수 용의자",
        "多名嫌疑犯": "다수 용의자",
        "多名疑犯": "다수 용의자",
        "多名嫌犯": "다수 용의자",
        "多個嫌犯": "다수 용의자",
        "嫌疑人分头行动": "용의자 분산 이동",
        "嫌犯分頭行動": "용의자 분산 이동",
        "嫌犯分散": "용의자 분산 이동",
        "嫌疑人分散": "용의자 분산 이동",
        "身份確認": "신원 확인",
        "身份确认": "신원 확인",
        "身份已確認": "신원 확인",
        "身份不明": "신원 미확인",
        "身份未知": "신원 미확인",
        "未确认身份": "신원 미확인",
        "未確認身份": "신원 미확인",
        "已确认身份": "신원 확인",
        "已確認身份": "신원 확인",
        "嫌犯已确认": "용의자 확인",
        "嫌犯已確認": "용의자 확인",
        "武装": "무장",
        "武裝": "무장",
        "已武装": "무장",
        "已武裝": "무장",
        "未武装": "비무장",
        "未武裝": "비무장",
        "unarmed": "비무장",
        "疑似武装": "무장 의심",
        "疑似武裝": "무장 의심",
        "持械": "무기 소지",
        "持枪": "총기 소지",
        "持槍": "총기 소지",
        "枪械": "총기",
        "槍械": "총기",
        "持有枪支": "총기 소지",
        "持有槍支": "총기 소지",
        "持有武器": "무장",
        "疑似持槍": "총기 소지 의심",
        "武器不明": "무장 여부 미확인",
        "武装状态未知": "무장 여부 미확인",
        "武裝狀態未知": "무장 여부 미확인",
        "危险": "위험",
        "危險": "위험",
        "高危": "고위험",
        "危险嫌犯": "위험 용의자",
        "危險嫌犯": "위험 용의자",
        "嫌犯逃逸": "용의자 도주",
        "嫌犯逃跑": "용의자 도주",
        "嫌犯在逃": "용의자 도주 중",
        "已发现嫌犯": "용의자 발견",
        "已發現嫌犯": "용의자 발견",
        "嫌犯失踪": "용의자 행방불명",
        "嫌犯失蹤": "용의자 행방불명",
        "搜索中": "수색 중",
        "搜寻中": "수색 중",
        "搜尋中": "수색 중",
        "正在搜索": "수색 중",
        "正在搜寻": "수색 중",
        "正在搜尋": "수색 중",
        "继续搜寻": "수색 계속",
        "繼續搜索": "수색 계속",
        "搜索结束": "수색 종료",
        "搜索結束": "수색 종료",
        "停止搜索": "수색 중단",
        "已下达搜索指令": "수색 지시",
        "已下達搜索指令": "수색 지시",
        "撤回": "철수",
        "撤离": "철수",
        "撤離": "철수",
        "增援": "지원 병력",
        "请求支援": "지원 요청",
        "請求支援": "지원 요청",
        "地面单位": "지상 병력",
        "地面單位": "지상 병력",
        "巡逻单位": "순찰 병력",
        "巡邏單位": "순찰 병력",
        "空中單位": "공중 지원",
        "空中支援": "공중 지원",
        "直升机支援": "헬기 지원",
        "直升機支援": "헬기 지원",
        "警用直升机": "경찰 헬기",
        "警用直升機": "경찰 헬기",
        "战术小队": "전술팀",
        "戰術小隊": "전술팀",
        "戰術單位": "전술 병력",
        "國安局": "국가안보국",
        "特警小队": "SWAT",
        "特警小隊": "SWAT",
        "道路封锁": "도로 차단",
        "道路封鎖": "도로 차단",
        "封锁": "차단",
        "封鎖": "차단",
        "路障": "도로 차단",
        "追踪信号丢失": "추적 신호 끊김",
        "追蹤信號丟失": "추적 신호 끊김",
        "追蹤信號已丟失": "추적 신호 끊김",
        "追蹤信號已恢復": "추적 신호 복구",
        "追蹤信號正常": "추적 신호 정상",
        "追踪器": "추적기",
        "追蹤器": "추적기",
        "信号丢失": "신호 끊김",
        "信號丟失": "신호 끊김",
        "信号恢复": "신호 복구",
        "信號恢復": "신호 복구",
        "失去目标": "용의자 놓침",
        "失去目標": "용의자 놓침",
        "失去目視": "용의자 놓침",
        "恢復目視": "용의자 재발견",
        "報告目視": "용의자 발견",
        "接到報案": "신고 접수",
        "疑似發現": "용의자 추정 발견",
        "上衣": "상의",
        "下衣": "하의",
        "头饰": "머리",
        "頭飾": "머리",
        "头部": "머리",
        "頭部": "머리",
        "suspect": "용의자",
        "suspects": "용의자",
        "suspect a": "용의자 A",
        "suspect b": "용의자 B",
        "suspect c": "용의자 C",
        "air unit": "공중 지원",
        "ground unit": "지상 병력",
        "backup": "지원 병력",
        "support": "지원 병력",
        "searching": "수색 중",
        "identity unknown": "신원 미확인",
        "identity unconfirmed": "신원 미확인",
        "weapon unknown": "무장 여부 미확인"
    },
    "color": {
        "黑": "검은색",
        "白": "흰색",
        "红": "빨간색",
        "紅": "빨간색",
        "蓝": "파란색",
        "藍": "파란색",
        "绿": "초록색",
        "綠": "초록색",
        "黄": "노란색",
        "黃": "노란색",
        "灰": "회색",
        "橙": "주황색",
        "紫": "보라색",
        "棕": "갈색",
        "褐": "갈색",
        "粉": "분홍색",
        "銀色": "은색",
        "紅色": "빨간색",
        "藍色": "파란색",
        "綠色": "초록색",
        "黃色": "노란색",
        "淺灰色": "연한 회색",
        "淺藍色": "하늘색",
        "深藍色": "짙은 파란색",
        "深紅色": "짙은 빨간색",
        "深綠色": "진초록색",
        "深绿色": "진초록색",
        "dark green": "진초록색",
        "浅绿色": "연초록색",
        "淺綠色": "연초록색",
        "light green": "연초록색",
        "军绿色": "군용 녹색",
        "軍綠色": "군용 녹색",
        "olive green": "올리브색",
        "橄榄绿": "올리브색",
        "橄欖綠": "올리브색",
        "多色": "여러 색상의",
        "迷彩": "위장 무늬",
        "camouflage": "위장 무늬"
    },
    "clothing": {
        "西裤": "정장 바지",
        "西褲": "정장 바지",
        "西装裤": "정장 바지",
        "西裝褲": "정장 바지",
        "正装裤": "정장 바지",
        "正裝褲": "정장 바지",
        "slacks": "정장 바지",
        "dress pants": "정장 바지",
        "suit trousers": "정장 바지",
        "dress trousers": "정장 바지",
        "西装外套": "정장 재킷",
        "西裝外套": "정장 재킷",
        "卡其裤": "카키색 바지",
        "卡其褲": "카키색 바지",
        "紧身裤": "몸에 붙는 바지",
        "緊身褲": "몸에 붙는 바지",
        "无袖上衣": "민소매 상의",
        "無袖上衣": "민소매 상의",
        "短袖": "반팔",
        "长袖": "긴팔",
        "長袖": "긴팔",
        "短袖上衣": "반팔 상의",
        "长袖上衣": "긴팔 상의",
        "長袖上衣": "긴팔 상의",
        "上衣": "상의",
        "下装": "하의",
        "下裝": "하의",
        "衬衣": "셔츠",
        "襯衣": "셔츠",
        "襯衫": "셔츠",
        "夹克衫": "재킷",
        "夾克": "재킷",
        "连帽外套": "후드 재킷",
        "連帽外套": "후드 재킷",
        "连帽衫": "후드티",
        "連帽衫": "후드티",
        "连帽卫衣": "후드티",
        "連帽衛衣": "후드티",
        "衛衣": "맨투맨",
        "背心": "민소매",
        "运动衫": "운동복 상의",
        "運動衫": "운동복 상의",
        "运动裤": "트레이닝 바지",
        "運動褲": "트레이닝 바지",
        "休闲裤": "캐주얼 바지",
        "休閒褲": "캐주얼 바지",
        "長褲": "바지",
        "短褲": "반바지",
        "褲子": "바지",
        "牛仔短裤": "데님 반바지",
        "牛仔短褲": "데님 반바지",
        "牛仔裤": "청바지",
        "牛仔褲": "청바지",
        "工裝褲": "카고 바지",
        "连体衣": "점프슈트",
        "連體衣": "점프슈트",
        "连体裤": "점프슈트",
        "連體褲": "점프슈트",
        "連衣裙": "원피스",
        "運動服": "트레이닝복",
        "針織帽": "비니",
        "鴨舌帽": "야구 모자",
        "棒球帽": "야구 모자",
        "頭盔": "헬멧",
        "頭巾": "두건",
        "口罩": "마스크",
        "面具": "가면",
        "防彈背心": "방탄조끼",
        "防彈衣": "방탄조끼",
        "運動鞋": "운동화",
        "手套": "장갑",
        "gloves": "장갑",
        "背包": "백팩",
        "backpack": "백팩",
        "眼镜": "안경",
        "眼鏡": "안경",
        "太阳镜": "선글라스",
        "太陽鏡": "선글라스"
    },
    "appearance": {
        "健壯體型": "건장한 체형",
        "健壮体型": "건장한 체형",
        "体格健壮": "건장한 체형",
        "體格健壯": "건장한 체형",
        "强壮": "건장한 체형",
        "強壯": "건장한 체형",
        "魁梧": "큰 체격",
        "中等体型": "보통 체형",
        "中等體型": "보통 체형",
        "普通体型": "보통 체형",
        "普通體型": "보통 체형",
        "瘦削": "마른 체형",
        "微胖": "약간 통통한 체형",
        "年龄不详": "나이 미확인",
        "年齡不詳": "나이 미확인",
        "年龄未知": "나이 미확인",
        "年齡未知": "나이 미확인",
        "成年人": "성인",
        "青少年": "청소년",
        "老年人": "고령자",
        "中年人": "중년",
        "年轻人": "젊은 사람",
        "年輕人": "젊은 사람",
        "男": "남성",
        "女": "여성",
        "男人": "남성",
        "女人": "여성",
        "黑人": "흑인",
        "白人": "백인",
        "亚裔": "아시아계",
        "亞裔": "아시아계",
        "拉丁裔": "라틴계",
        "年轻男子": "젊은 남성",
        "年輕男子": "젊은 남성",
        "年轻女子": "젊은 여성",
        "年輕女子": "젊은 여성",
        "中年男子": "중년 남성",
        "中年女子": "중년 여성",
        "身材高大": "큰 체격",
        "身材瘦小": "마르고 작은 체격",
        "瘦高": "키 크고 마른 체형",
        "高瘦": "키 크고 마른 체형",
        "健壮": "건장한 체형",
        "健壯": "건장한 체형",
        "短髮": "짧은 머리",
        "長髮": "긴 머리",
        "黑髮": "검은 머리",
        "金髮": "금발",
        "棕髮": "갈색 머리",
        "捲髮": "곱슬머리",
        "鬍鬚": "수염",
        "紋身": "문신",
        "刺青": "문신",
        "疤痕": "흉터",
        "眼鏡": "안경",
        "太陽鏡": "선글라스",
        "墨鏡": "선글라스",
        "戴眼镜": "안경 착용",
        "戴眼鏡": "안경 착용",
        "戴帽子": "모자 착용",
        "戴口罩": "마스크 착용",
        "外貌未知": "인상착의 미확인",
        "外貌不详": "인상착의 미확인",
        "外貌不詳": "인상착의 미확인",
        "已知外貌": "인상착의 확인"
    },
    "vehicle": {
        "车": "차량",
        "車": "차량",
        "车辆": "차량",
        "車輛": "차량",
        "轎車": "승용차",
        "汽車": "자동차",
        "小轿车": "승용차",
        "小轎車": "승용차",
        "越野車": "SUV",
        "运动型多用途车": "SUV",
        "運動型多用途車": "SUV",
        "卡車": "트럭",
        "貨車": "트럭",
        "货车": "트럭",
        "厢式车": "밴",
        "廂式車": "밴",
        "廂式貨車": "밴",
        "麵包車": "밴",
        "皮卡車": "픽업트럭",
        "摩托": "오토바이",
        "摩托車": "오토바이",
        "機車": "오토바이",
        "自行車": "자전거",
        "單車": "자전거",
        "跑車": "스포츠카",
        "敞篷車": "컨버터블",
        "旅行車": "스테이션 왜건",
        "公交車": "버스",
        "巴士": "버스",
        "直升機": "헬리콥터",
        "快艇": "고속 보트",
        "speedboat": "고속 보트",
        "小船": "소형 보트",
        "船只": "선박",
        "船隻": "선박",
        "步行中": "도보 이동",
        "徒步逃跑": "도보 도주",
        "步行逃跑": "도보 도주",
        "车辆未知": "차량 미확인",
        "車輛未知": "차량 미확인",
        "車輛不明": "차량 미확인",
        "未知車輛": "차량 미확인"
    },
    "location": {
        "道路": "도로",
        "街道": "도로",
        "十字路口": "교차로",
        "交叉口": "교차로",
        "交叉路口": "교차로",
        "停車場": "주차장",
        "停车库": "주차장",
        "停車庫": "주차장",
        "加油站": "주유소",
        "加氣站": "가스 충전소",
        "橋": "다리",
        "桥": "다리",
        "橋梁": "다리",
        "高速路": "고속도로",
        "公路": "도로",
        "小巷": "골목",
        "巷子": "골목",
        "海灘": "해변",
        "機場": "공항",
        "碼頭": "부두",
        "码头": "부두",
        "倉庫": "창고",
        "醫院": "병원",
        "警察局": "경찰서",
        "警局": "경찰서",
        "建筑工地": "공사장",
        "建築工地": "공사장",
        "住宅區": "주택가",
        "公園": "공원",
        "商场": "쇼핑몰",
        "商場": "쇼핑몰",
        "购物中心": "쇼핑센터",
        "購物中心": "쇼핑센터",
        "便利店": "편의점",
        "超市": "슈퍼마켓",
        "餐厅": "식당",
        "餐廳": "식당",
        "酒吧": "바",
        "酒店": "호텔",
        "旅馆": "숙박시설",
        "旅館": "숙박시설",
        "海岸": "해안",
        "河边": "강변",
        "河邊": "강변",
        "市中心": "도심",
        "隧道": "터널",
        "码头附近": "부두 인근",
        "碼頭附近": "부두 인근",
        "未知位置": "위치 미확인",
        "地点不明": "위치 미확인",
        "地點不明": "위치 미확인",
        "rideme": "라이드미",
        "ride me": "라이드미"
    }
})
    readonly property var koReviewedTerms: ({
    "status": {
        "信號丟失（舊通報）": "신호 끊김 (이전 보고)",
        "信號中斷": "신호 끊김",
        "信號已恢復": "신호 복구",
        "信號恢復（舊通報）": "신호 복구 (이전 보고)",
        "停止搜寻": "수색 중단",
        "兩人": "2명",
        "兩名嫌犯分頭行動": "용의자 2명 분산 이동",
        "分頭逃跑": "분산 도주",
        "區域警戒 · 特徵已知": "지역 경계 · 인상착의 확보",
        "區域警戒 · 特徵未知": "지역 경계 · 인상착의 미확인",
        "半自動槍械": "반자동 총기",
        "可能携带枪枝": "총기 소지 가능성",
        "可能攜帶刀具": "칼 소지 가능성",
        "可能攜帶半自動槍械": "반자동 총기 소지 가능성",
        "可能攜帶手槍": "권총 소지 가능성",
        "可能攜帶榴彈發射器": "유탄 발사기 소지 가능성",
        "可能攜帶槍支": "총기 소지 가능성",
        "可能攜帶機槍": "기관총 소지 가능성",
        "可能攜帶步槍": "소총 소지 가능성",
        "可能攜帶火箭筒": "RPG 소지 가능성",
        "可能攜帶狙擊步槍": "저격 소총 소지 가능성",
        "可能攜帶球棒": "야구 방망이 소지 가능성",
        "可能攜帶突擊步槍": "돌격소총 소지 가능성",
        "可能攜帶衝鋒槍": "기관단총 소지 가능성",
        "可能攜帶重機槍": "중기관총 소지 가능성",
        "可能攜帶霰彈槍": "산탄총 소지 가능성",
        "各單位正在請求空中支援": "전 병력 공중 지원 요청 중",
        "單名嫌犯": "용의자 1명",
        "国安局": "국가안보국",
        "國安局各單位已到場": "국가안보국 현장 도착",
        "國安局各單位已到達現場": "국가안보국 현장 도착",
        "國安局各單位已抵達現場": "국가안보국 현장 도착",
        "國安局各單位已撤回": "국가안보국 철수 완료",
        "國安局各單位已派遣": "국가안보국 출동 지시",
        "國安局各單位待命": "국가안보국 대기",
        "國安局各單位撤回": "국가안보국 철수 지시",
        "國安局各單位暫時無法出動": "국가안보국 일시 출동 불가",
        "國安局各單位正在到達現場": "국가안보국 현장 접근 중",
        "國安局各單位正在前往": "국가안보국 이동 중",
        "國安局各單位正在加油": "국가안보국 급유 중",
        "國安局各單位正在抵達": "국가안보국 현장 접근 중",
        "國安局各單位正在抵達現場": "국가안보국 현장 접근 중",
        "國安局各單位正在撤回": "국가안보국 철수 중",
        "國安局各單位正在趕來": "국가안보국 이동 중",
        "國安局各單位正在返回基地": "국가안보국 기지 복귀 중",
        "國安局各單位正在返回基地加油": "국가안보국 기지 복귀 후 급유 예정",
        "國安局各單位正在部署": "국가안보국 배치 중",
        "國安局各單位正在降落加油": "국가안보국 착륙 후 급유 중",
        "國安局各單位正抵達現場": "국가안보국 현장 접근 중",
        "國安局各單位現正趕來": "국가안보국 이동 중",
        "國安局各單位目前正在加油": "국가안보국 급유 중",
        "國安局各單位目前正在加油，暫時無法出動": "국가안보국 급유 중 · 출동 불가",
        "多个嫌犯": "다수 용의자",
        "多名嫌犯可能持械，正在設法確認": "다수 용의자 무기 소지 가능성 · 확인 중",
        "多名嫌犯可能持械，確認結果稍後通報": "다수 용의자 무기 소지 가능성 · 확인 결과 추후 통보",
        "多名嫌犯已經分開": "다수 용의자 분산 이동",
        "多名嫌犯持有半自動槍械": "다수 용의자 반자동 총기 소지",
        "多名嫌犯持有手槍": "다수 용의자 권총 소지",
        "多名嫌犯持有榴彈發射器": "다수 용의자 유탄 발사기 소지",
        "多名嫌犯持有機槍": "다수 용의자 기관총 소지",
        "多名嫌犯持有步槍": "다수 용의자 소총 소지",
        "多名嫌犯持有狙擊步槍": "다수 용의자 저격 소총 소지",
        "多名嫌犯持有突擊步槍": "다수 용의자 돌격소총 소지",
        "多名嫌犯持有衝鋒槍": "다수 용의자 기관단총 소지",
        "多名嫌犯持有重機槍": "다수 용의자 중기관총 소지",
        "多名嫌犯持有霰彈槍": "다수 용의자 산탄총 소지",
        "多名嫌犯攜帶刀具": "다수 용의자 칼 소지",
        "多名嫌犯攜帶半自動槍械": "다수 용의자 반자동 총기 소지",
        "多名嫌犯攜帶手槍": "다수 용의자 권총 소지",
        "多名嫌犯攜帶榴彈發射器": "다수 용의자 유탄 발사기 소지",
        "多名嫌犯攜帶機槍": "다수 용의자 기관총 소지",
        "多名嫌犯攜帶步槍": "다수 용의자 소총 소지",
        "多名嫌犯攜帶火箭筒": "다수 용의자 RPG 소지",
        "多名嫌犯攜帶狙擊步槍": "다수 용의자 저격 소총 소지",
        "多名嫌犯攜帶球棒": "다수 용의자 야구 방망이 소지",
        "多名嫌犯攜帶突擊步槍": "다수 용의자 돌격소총 소지",
        "多名嫌犯攜帶衝鋒槍": "다수 용의자 기관단총 소지",
        "多名嫌犯攜帶重機槍": "다수 용의자 중기관총 소지",
        "多名嫌犯攜帶霰彈槍": "다수 용의자 산탄총 소지",
        "失去目视": "용의자 놓침",
        "嫌犯仍然在逃": "용의자 도주 중",
        "嫌犯分头行动": "용의자 분산 이동",
        "嫌犯分開行動": "용의자 분산 이동",
        "嫌犯可能持械，正在設法確認": "용의자 무기 소지 가능성 · 확인 중",
        "嫌犯可能持械，確認結果稍後通報": "용의자 무기 소지 가능성 · 확인 결과 추후 통보",
        "嫌犯失去踪迹": "용의자 추적 실패",
        "嫌犯失去蹤跡": "용의자 추적 실패",
        "嫌犯已投降": "용의자 투항",
        "嫌犯已被拘留": "용의자 구금",
        "嫌犯持有半自動槍械": "용의자 반자동 총기 소지",
        "嫌犯持有手槍": "용의자 권총 소지",
        "嫌犯持有榴彈發射器": "용의자 유탄 발사기 소지",
        "嫌犯持有機槍": "용의자 기관총 소지",
        "嫌犯持有步槍": "용의자 소총 소지",
        "嫌犯持有狙擊步槍": "용의자 저격 소총 소지",
        "嫌犯持有突擊步槍": "용의자 돌격소총 소지",
        "嫌犯持有衝鋒槍": "용의자 기관단총 소지",
        "嫌犯持有重機槍": "용의자 중기관총 소지",
        "嫌犯持有霰彈槍": "용의자 산탄총 소지",
        "嫌犯攜帶刀具": "용의자 칼 소지",
        "嫌犯攜帶半自動槍械": "용의자 반자동 총기 소지",
        "嫌犯攜帶手槍": "용의자 권총 소지",
        "嫌犯攜帶榴彈發射器": "용의자 유탄 발사기 소지",
        "嫌犯攜帶機槍": "용의자 기관총 소지",
        "嫌犯攜帶步槍": "용의자 소총 소지",
        "嫌犯攜帶火箭筒": "용의자 RPG 소지",
        "嫌犯攜帶狙擊步槍": "용의자 저격 소총 소지",
        "嫌犯攜帶球棒": "용의자 야구 방망이 소지",
        "嫌犯攜帶突擊步槍": "용의자 돌격소총 소지",
        "嫌犯攜帶衝鋒槍": "용의자 기관단총 소지",
        "嫌犯攜帶重機槍": "용의자 중기관총 소지",
        "嫌犯攜帶霰彈槍": "용의자 산탄총 소지",
        "嫌犯身份已確認": "용의자 신원 확인",
        "嫌犯逃离现场": "용의자 현장 이탈",
        "嫌犯逃離現場": "용의자 현장 이탈",
        "嫌疑人分頭行動": "용의자 분산 이동",
        "已失去被盜車輛的追蹤器信號": "도난 차량 추적기 신호 끊김",
        "已恢復目視": "용의자 재발견",
        "已目視確認嫌犯": "용의자 목격 확인",
        "已確認多名嫌犯持械，接近時保持謹慎": "다수 용의자 무기 소지 확인 · 접근 주의",
        "已確認嫌犯持械，接近時保持謹慎": "용의자 무기 소지 확인 · 접근 주의",
        "已確認攜帶刀具": "칼 소지 확인",
        "已確認攜帶半自動槍械": "반자동 총기 소지 확인",
        "已確認攜帶手槍": "권총 소지 확인",
        "已確認攜帶榴彈發射器": "유탄 발사기 소지 확인",
        "已確認攜帶機槍": "기관총 소지 확인",
        "已確認攜帶步槍": "소총 소지 확인",
        "已確認攜帶火箭筒": "RPG 소지 확인",
        "已確認攜帶狙擊步槍": "저격 소총 소지 확인",
        "已確認攜帶球棒": "야구 방망이 소지 확인",
        "已確認攜帶突擊步槍": "돌격소총 소지 확인",
        "已確認攜帶衝鋒槍": "기관단총 소지 확인",
        "已確認攜帶重機槍": "중기관총 소지 확인",
        "已確認攜帶霰彈槍": "산탄총 소지 확인",
        "已重新收到追蹤器信號。請等待進一步消息": "추적기 신호 재수신 · 추가 정보 대기",
        "急需戰術支援": "전술팀 긴급 요청",
        "急需海岸警衛隊支援": "해안경비대 지원 긴급 요청",
        "急需狙擊手支援": "저격수 지원 긴급 요청",
        "急需軍方支援": "군 지원 긴급 요청",
        "恢复目视": "용의자 재발견",
        "战术单位": "전술 병력",
        "戰術單位正在到達": "전술 병력 현장 접근 중",
        "手槍": "권총",
        "扩大搜寻范围": "수색 범위 확대",
        "报告目视": "용의자 발견",
        "持半自動槍械": "반자동 총기 소지",
        "持手槍": "권총 소지",
        "持有半自動槍械": "반자동 총기 소지",
        "持有手槍": "권총 소지",
        "持有榴彈發射器": "유탄 발사기 소지",
        "持有槍械": "총기 소지",
        "持有機槍": "기관총 소지",
        "持有步槍": "소총 소지",
        "持有狙擊步槍": "저격 소총 소지",
        "持有突擊步槍": "돌격소총 소지",
        "持有衝鋒槍": "기관단총 소지",
        "持有重機槍": "중기관총 소지",
        "持有霰彈槍": "산탄총 소지",
        "持榴彈發射器": "유탄 발사기 소지",
        "持機槍": "기관총 소지",
        "持步槍": "소총 소지",
        "持狙擊步槍": "저격 소총 소지",
        "持突擊步槍": "돌격소총 소지",
        "持衝鋒槍": "기관단총 소지",
        "持重機槍": "중기관총 소지",
        "持霰彈槍": "산탄총 소지",
        "接到报案": "신고 접수",
        "接報多名嫌犯可能攜帶武器，請等待確認": "다수 용의자 무기 소지 가능성 신고 · 확인 대기",
        "接報嫌犯可能攜帶武器，請等待確認": "용의자 무기 소지 가능성 신고 · 확인 대기",
        "搜索区域扩大": "수색 구역 확대",
        "搜索區域擴大": "수색 구역 확대",
        "搜索暂停": "수색 일시 중단",
        "搜索暫停": "수색 일시 중단",
        "搜索通報": "수색 상황",
        "擴大搜索範圍": "수색 범위 확대",
        "攜帶半自動槍械": "반자동 총기 소지",
        "攜帶手槍": "권총 소지",
        "攜帶榴彈發射器": "유탄 발사기 소지",
        "攜帶機槍": "기관총 소지",
        "攜帶步槍": "소총 소지",
        "攜帶武器": "무장",
        "攜帶火箭筒": "RPG 소지",
        "攜帶狙擊步槍": "저격 소총 소지",
        "攜帶球棒": "야구 방망이 소지",
        "攜帶突擊步槍": "돌격소총 소지",
        "攜帶衝鋒槍": "기관단총 소지",
        "攜帶重機槍": "중기관총 소지",
        "攜帶霰彈槍": "산탄총 소지",
        "支援已取消": "지원 취소",
        "支援正在撤离": "지원 병력 철수 중",
        "支援正在撤離": "지원 병력 철수 중",
        "无武器": "비무장",
        "未看見目標": "목표 미확인",
        "榴彈發射器": "유탄 발사기",
        "機槍": "기관총",
        "正在核实身份": "신원 확인 중",
        "正在核實身份": "신원 확인 중",
        "正在請求空中支援": "공중 지원 요청 중",
        "正在響應": "출동 중",
        "步槍": "소총",
        "武裝情況不明": "무장 여부 미확인",
        "海岸警衛隊各單位已到場": "해안 경비대 현장 도착",
        "海岸警衛隊各單位已到達現場": "해안 경비대 현장 도착",
        "海岸警衛隊各單位已抵達現場": "해안 경비대 현장 도착",
        "海岸警衛隊各單位已撤回": "해안 경비대 철수 완료",
        "海岸警衛隊各單位已派遣": "해안 경비대 출동 지시",
        "海岸警衛隊各單位待命": "해안 경비대 대기",
        "海岸警衛隊各單位撤回": "해안 경비대 철수 지시",
        "海岸警衛隊各單位暫時無法出動": "해안 경비대 일시 출동 불가",
        "海岸警衛隊各單位正在到達現場": "해안 경비대 현장 접근 중",
        "海岸警衛隊各單位正在前往": "해안 경비대 이동 중",
        "海岸警衛隊各單位正在加油": "해안 경비대 급유 중",
        "海岸警衛隊各單位正在抵達": "해안 경비대 현장 접근 중",
        "海岸警衛隊各單位正在抵達現場": "해안 경비대 현장 접근 중",
        "海岸警衛隊各單位正在撤回": "해안 경비대 철수 중",
        "海岸警衛隊各單位正在趕來": "해안 경비대 이동 중",
        "海岸警衛隊各單位正在返回基地": "해안 경비대 기지 복귀 중",
        "海岸警衛隊各單位正在返回基地加油": "해안 경비대 기지 복귀 후 급유 예정",
        "海岸警衛隊各單位正在部署": "해안 경비대 배치 중",
        "海岸警衛隊各單位正在降落加油": "해안 경비대 착륙 후 급유 중",
        "海岸警衛隊各單位正抵達現場": "해안 경비대 현장 접근 중",
        "海岸警衛隊各單位現正趕來": "해안 경비대 이동 중",
        "海岸警衛隊各單位目前正在加油": "해안 경비대 급유 중",
        "海岸警衛隊各單位目前正在加油，暫時無法出動": "해안 경비대 급유 중 · 출동 불가",
        "海岸警衛隊單位": "해안 경비대",
        "無武器": "비무장",
        "特警單位正在到達": "SWAT 현장 접근 중",
        "狙擊步槍": "저격 소총",
        "現場多個單位沒有回應": "현장 병력 다수 응답 없음",
        "現正派出戰術支援": "전술팀 출동 중",
        "現正派出海岸警衛隊支援": "해안경비대 지원 출동 중",
        "現正派出狙擊手支援": "저격수 지원 출동 중",
        "現正派出軍方支援": "군 지원 출동 중",
        "疑似发现": "용의자 추정 발견",
        "疑似攜帶刀具": "칼 소지 의심",
        "疑似攜帶半自動槍械": "반자동 총기 소지 의심",
        "疑似攜帶手槍": "권총 소지 의심",
        "疑似攜帶榴彈發射器": "유탄 발사기 소지 의심",
        "疑似攜帶機槍": "기관총 소지 의심",
        "疑似攜帶步槍": "소총 소지 의심",
        "疑似攜帶火箭筒": "RPG 소지 의심",
        "疑似攜帶狙擊步槍": "저격 소총 소지 의심",
        "疑似攜帶球棒": "야구 방망이 소지 의심",
        "疑似攜帶突擊步槍": "돌격소총 소지 의심",
        "疑似攜帶衝鋒槍": "기관단총 소지 의심",
        "疑似攜帶重機槍": "중기관총 소지 의심",
        "疑似攜帶霰彈槍": "산탄총 소지 의심",
        "監控錄像": "CCTV 영상",
        "目擊來電": "목격 신고",
        "確認攜帶刀具": "칼 소지 확인",
        "確認攜帶半自動槍械": "반자동 총기 소지 확인",
        "確認攜帶手槍": "권총 소지 확인",
        "確認攜帶榴彈發射器": "유탄 발사기 소지 확인",
        "確認攜帶機槍": "기관총 소지 확인",
        "確認攜帶步槍": "소총 소지 확인",
        "確認攜帶火箭筒": "RPG 소지 확인",
        "確認攜帶狙擊步槍": "저격 소총 소지 확인",
        "確認攜帶球棒": "야구 방망이 소지 확인",
        "確認攜帶突擊步槍": "돌격소총 소지 확인",
        "確認攜帶衝鋒槍": "기관단총 소지 확인",
        "確認攜帶重機槍": "중기관총 소지 확인",
        "確認攜帶霰彈槍": "산탄총 소지 확인",
        "空中二號已到現場": "항공 2호 현장 도착",
        "空中单位": "공중 지원",
        "突擊步槍": "돌격소총",
        "繼續搜查": "수색 계속",
        "继续搜索": "수색 계속",
        "衝鋒槍": "기관단총",
        "請求坦克支援": "전차 지원 요청",
        "請求增派裝甲運兵車": "병력 수송 장갑차 증원 요청",
        "請求戰術支援": "전술팀 요청",
        "請求海岸警衛隊支援": "해안경비대 지원 요청",
        "請求特警支援": "SWAT 요청",
        "請求狙擊手支援": "저격수 지원 요청",
        "請求空中支援": "공중 지원 요청",
        "請求軍方支援": "군 지원 요청",
        "警員目視": "경찰관 목격",
        "警犬單位正在趕來並追蹤目標": "K9 경찰견 부대 이동 및 추적 중",
        "路障已設置": "도로 차단 완료",
        "身份尚未确认": "신원 미확인",
        "身份尚未確認": "신원 미확인",
        "身份已确认": "신원 확인",
        "身份未確認": "신원 미확인",
        "身分已确认": "신원 확인",
        "追踪信号已丢失": "추적 신호 끊김",
        "追踪信号已恢复": "추적 신호 복구",
        "追踪信号正常": "추적 신호 정상",
        "追踪器信号中断": "추적기 신호 끊김",
        "追踪器信号微弱": "추적기 신호 약함",
        "追蹤信號已恢復，等待進一步信息": "추적 신호 복구 · 추가 정보 대기",
        "追蹤信號（舊通報）": "추적 신호 (이전 보고)",
        "追蹤器位置更新": "추적기 위치 갱신",
        "追蹤器信號中斷": "추적기 신호 끊김",
        "追蹤器信號微弱": "추적기 신호 약함",
        "追蹤器信號恢復": "추적기 신호 복구",
        "追蹤器信號正常": "추적기 신호 정상",
        "重機槍": "중기관총",
        "需要戰術支援": "전술팀 필요",
        "需要海岸警衛隊支援": "해안경비대 지원 필요",
        "需要狙擊手支援": "저격수 지원 필요",
        "需要軍方支援": "군 지원 필요",
        "霰彈槍": "산탄총",
        "額外警力已到場": "추가 병력 현장 도착",
        "額外警力已到達現場": "추가 병력 현장 도착",
        "額外警力已抵達現場": "추가 병력 현장 도착",
        "額外警力已撤回": "추가 병력 철수 완료",
        "額外警力已派遣": "추가 병력 출동 지시",
        "額外警力待命": "추가 병력 대기",
        "額外警力撤回": "추가 병력 철수 지시",
        "額外警力暫時無法出動": "추가 병력 일시 출동 불가",
        "額外警力正在到達現場": "추가 병력 현장 접근 중",
        "額外警力正在前往": "추가 병력 이동 중",
        "額外警力正在加油": "추가 병력 급유 중",
        "額外警力正在抵達": "추가 병력 현장 접근 중",
        "額外警力正在抵達現場": "추가 병력 현장 접근 중",
        "額外警力正在撤回": "추가 병력 철수 중",
        "額外警力正在趕來": "추가 병력 이동 중",
        "額外警力正在返回基地": "추가 병력 기지 복귀 중",
        "額外警力正在返回基地加油": "추가 병력 기지 복귀 후 급유 예정",
        "額外警力正在部署": "추가 병력 배치 중",
        "額外警力正在降落加油": "추가 병력 착륙 후 급유 중",
        "額外警力正抵達現場": "추가 병력 현장 접근 중",
        "額外警力現正趕來": "추가 병력 이동 중",
        "額外警力目前正在加油": "추가 병력 급유 중",
        "額外警力目前正在加油，暫時無法出動": "추가 병력 급유 중 · 출동 불가",
        "嫌犯已弃车": "용의자 차량 버림",
        "嫌犯已棄車": "용의자 차량 버림",
        "嫌犯换车": "용의자 차량 변경",
        "嫌犯換車": "용의자 차량 변경",
        "嫌犯上车": "용의자 차량 탑승",
        "嫌犯上車": "용의자 차량 탑승",
        "嫌犯下车": "용의자 차량 하차",
        "嫌犯下車": "용의자 차량 하차",
        "嫌犯徒步逃跑": "용의자 도보 도주",
        "嫌犯仍在车内": "용의자 차량 내부에 있음",
        "嫌犯仍在車內": "용의자 차량 내부에 있음",
        "车辆已找到": "차량 발견",
        "車輛已找到": "차량 발견",
        "车辆已被遗弃": "차량 버려진 상태",
        "車輛已被遺棄": "차량 버려진 상태",
        "已确认武装": "무장 확인",
        "已確認武裝": "무장 확인",
        "警犬": "K9 경찰견 부대",
        "警犬单位": "K9 경찰견 부대",
        "警犬單位": "K9 경찰견 부대",
        "k9": "K9 경찰견 부대",
        "k-9": "K9 경찰견 부대",
        "k9 unit": "K9 경찰견 부대",
        "canine unit": "K9 경찰견 부대",
        "巡逻车": "순찰 병력",
        "巡邏車": "순찰 병력",
        "巡警": "순찰 병력",
        "巡逻警员": "순찰 병력",
        "巡邏警員": "순찰 병력",
        "巡逻队": "순찰 병력",
        "巡邏隊": "순찰 병력",
        "巡逻警力": "순찰 병력",
        "巡邏警力": "순찰 병력",
        "patrol unit": "순찰 병력",
        "地面支援": "지상 지원",
        "地面部队": "지상 지원",
        "地面部隊": "지상 지원",
        "地面警力": "지상 지원",
        "ground support": "지상 지원",
        "增援单位": "지원 병력",
        "增援單位": "지원 병력",
        "增援警力": "지원 병력",
        "支援单位": "지원 병력",
        "支援單位": "지원 병력",
        "支援警力": "지원 병력",
        "后援": "지원 병력",
        "後援": "지원 병력",
        "后备单位": "지원 병력",
        "後備單位": "지원 병력",
        "backup unit": "지원 병력",
        "警员": "경찰 병력",
        "警員": "경찰 병력",
        "警察": "경찰 병력",
        "警方": "경찰 병력",
        "执法单位": "경찰 병력",
        "執法單位": "경찰 병력",
        "警察单位": "경찰 병력",
        "警察單位": "경찰 병력",
        "警力": "경찰 병력",
        "police unit": "경찰 병력",
        "直升机": "헬기 지원",
        "直升機": "헬기 지원",
        "警用直升机": "경찰 헬기",
        "警用直升機": "경찰 헬기",
        "helicopter": "헬기 지원",
        "helicopter unit": "헬기 지원",
        "航空单位": "공중 지원",
        "航空單位": "공중 지원",
        "航空支援": "공중 지원",
        "空中警力": "공중 지원",
        "空中部队": "공중 지원",
        "空中部隊": "공중 지원",
        "空中一号": "항공 1호",
        "空中一號": "항공 1호",
        "空中1号": "항공 1호",
        "空中1號": "항공 1호",
        "航空一号": "항공 1호",
        "航空一號": "항공 1호",
        "air one": "항공 1호",
        "空中二号": "항공 2호",
        "空中二號": "항공 2호",
        "空中2号": "항공 2호",
        "空中2號": "항공 2호",
        "航空二号": "항공 2호",
        "航空二號": "항공 2호",
        "air two": "항공 2호",
        "战术支援": "전술팀",
        "戰術支援": "전술팀",
        "战术部队": "전술팀",
        "戰術部隊": "전술팀",
        "战术队": "전술팀",
        "戰術隊": "전술팀",
        "tactical": "전술팀",
        "特种警察": "SWAT",
        "特種警察": "SWAT",
        "特警队": "SWAT",
        "特警隊": "SWAT",
        "特警单位": "SWAT",
        "特警單位": "SWAT",
        "特警支援": "SWAT",
        "swat unit": "SWAT",
        "联邦探员": "연방 요원",
        "聯邦探員": "연방 요원",
        "联邦单位": "연방 요원",
        "聯邦單位": "연방 요원",
        "federal agents": "연방 요원",
        "海岸警卫队": "해안경비대",
        "海岸警衛隊": "해안경비대",
        "coast guard": "해안경비대",
        "水上单位": "수상 지원",
        "水上單位": "수상 지원",
        "海上单位": "수상 지원",
        "海上單位": "수상 지원",
        "水上支援": "수상 지원",
        "marine unit": "수상 지원",
        "救护车": "구급차",
        "救護車": "구급차",
        "ambulance": "구급차",
        "消防队": "소방대",
        "消防隊": "소방대",
        "fire department": "소방대",
        "已到场": "현장 도착",
        "已到場": "현장 도착",
        "到达现场": "현장 도착",
        "到達現場": "현장 도착",
        "抵达现场": "현장 도착",
        "抵達現場": "현장 도착",
        "已抵达现场": "현장 도착",
        "已抵達現場": "현장 도착",
        "已到达现场": "현장 도착",
        "已到達現場": "현장 도착",
        "到场": "현장 도착",
        "到場": "현장 도착",
        "on scene": "현장 도착",
        "正在前往": "이동 중",
        "正在赶往": "이동 중",
        "正在趕往": "이동 중",
        "正在路上": "이동 중",
        "在路上": "이동 중",
        "en route": "이동 중",
        "已派遣": "출동 지시",
        "已出动": "출동 지시",
        "已出動": "출동 지시",
        "已调派": "출동 지시",
        "已調派": "출동 지시",
        "dispatched": "출동 지시",
        "正在部署": "배치 중",
        "部署中": "배치 중",
        "deploying": "배치 중",
        "正在撤离": "철수 중",
        "正在撤離": "철수 중",
        "正在撤回": "철수 중",
        "withdrawing": "철수 중",
        "已撤离": "철수 완료",
        "已撤離": "철수 완료",
        "已撤回": "철수 완료",
        "withdrawn": "철수 완료",
        "不可用": "지원 불가",
        "无法支援": "지원 불가",
        "無法支援": "지원 불가",
        "unavailable": "지원 불가",
        "待命": "대기",
        "stand by": "대기",
        "已授权": "승인",
        "已授權": "승인",
        "authorized": "승인",
        "请求": "요청",
        "請求": "요청",
        "requested": "요청",
        "疑似持枪": "총기 소지 의심",
        "疑似持槍": "총기 소지 의심",
        "可能持有枪械": "총기 소지 의심",
        "可能持有槍械": "총기 소지 의심",
        "可能有武器": "무기 소지 가능성",
        "可能携有武器": "무기 소지 가능성",
        "可能攜有武器": "무기 소지 가능성",
        "持刀": "흉기 소지",
        "携带刀具": "흉기 소지",
        "攜帶刀具": "흉기 소지",
        "武器已确认": "무기 소지 확인",
        "武器已確認": "무기 소지 확인",
        "未发现武器": "무기 발견되지 않음",
        "未發現武器": "무기 발견되지 않음",
        "高风险": "고위험",
        "高風險": "고위험",
        "低风险": "저위험",
        "低風險": "저위험",
        "嫌犯已被捕": "용의자 체포",
        "嫌犯被捕": "용의자 체포",
        "嫌犯已被逮捕": "용의자 체포",
        "嫌疑人被捕": "용의자 체포",
        "嫌犯已逃脱": "용의자 도주",
        "嫌犯已逃脫": "용의자 도주",
        "嫌犯位置未知": "용의자 위치 미확인",
        "嫌疑人位置不明": "용의자 위치 미확인",
        "警犬小队": "K9 경찰견 부대",
        "警犬小隊": "K9 경찰견 부대",
        "警犬小队已到达现场": "K9 경찰견 부대 현장 도착",
        "警犬小隊已到達現場": "K9 경찰견 부대 현장 도착",
        "特警已到场": "SWAT 현장 도착",
        "特警現已到場": "SWAT 현장 도착",
        "特警现已到场": "SWAT 현장 도착",
        "空中二号已抵达现场": "항공 2호 현장 도착",
        "空中二号已到达现场": "항공 2호 현장 도착",
        "空中二号已到现场": "항공 2호 현장 도착",
        "空中一号已到达现场": "항공 1호 현장 도착",
        "海岸警卫队各单位": "해안 경비대",
        "海岸警衛隊各單位": "해안 경비대",
        "海岸警卫队单位": "해안 경비대",
        "国安局各单位": "국가안보국",
        "國安局各單位": "국가안보국",
        "国安局单位": "국가안보국",
        "國安局單位": "국가안보국",
        "更多警力": "추가 병력",
        "额外警力": "추가 병력",
        "額外警力": "추가 병력",
        "更多单位": "추가 병력",
        "更多單位": "추가 병력",
        "增援单位正在抵达": "지원 병력 현장 접근 중",
        "增援单位正在抵达现场": "지원 병력 현장 접근 중",
        "增援單位正在抵達現場": "지원 병력 현장 접근 중",
        "特警单位正在到达现场": "SWAT 현장 접근 중",
        "特警单位正在到达": "SWAT 현장 접근 중",
        "特警單位正在到達現場": "SWAT 현장 접근 중",
        "更多警力正在抵达现场": "추가 병력 현장 접근 중",
        "更多警力正抵达现场": "추가 병력 현장 접근 중",
        "海岸警卫队各单位正在抵达": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正在抵达现场": "해안 경비대 현장 접근 중",
        "海岸警卫队正抵达现场": "해안 경비대 현장 접근 중",
        "国安局各单位正在抵达": "국가안보국 현장 접근 중",
        "国安局各单位正在抵达现场": "국가안보국 현장 접근 중",
        "战术单位正在到达": "전술 병력 현장 접근 중",
        "战术单位正抵达现场": "전술 병력 현장 접근 중",
        "警犬单位正在赶来并追踪目标": "K9 경찰견 부대 이동 및 추적 중",
        "现场多个单位没有回应": "현장 병력 다수 응답 없음",
        "军方支援": "군 지원",
        "軍方支援": "군 지원",
        "军方增援": "군 증원 병력",
        "軍方增援": "군 증원 병력",
        "军事支援": "군 지원",
        "軍事支援": "군 지원",
        "狙击手支援": "저격수 지원",
        "狙擊手支援": "저격수 지원",
        "狙击手": "저격수",
        "狙擊手": "저격수",
        "坦克支援": "전차 지원",
        "坦克": "전차",
        "装甲单位": "장갑 병력",
        "裝甲單位": "장갑 병력",
        "装甲运兵车": "병력 수송 장갑차",
        "裝甲運兵車": "병력 수송 장갑차",
        "增援力量": "증원 병력",
        "增援兵力": "증원 병력",
        "所有出警单位": "전 출동 병력",
        "所有出警單位": "전 출동 병력",
        "各单位": "전 병력",
        "各單位": "전 병력",
        "海岸警卫队支援": "해안경비대 지원",
        "海岸警衛隊支援": "해안경비대 지원",
        "military support": "군 지원",
        "military reinforcements": "군 증원 병력",
        "sniper support": "저격수 지원",
        "tank support": "전차 지원",
        "armored units": "장갑 병력",
        "reinforcements": "증원 병력",
        "coastguard support": "해안경비대 지원",
        "coast guard support": "해안경비대 지원",
        "apc reinforcements": "장갑차 증원 병력",
        "tactical support": "전술팀",
        "正在增派警力": "병력 증원 중",
        "请求增派单位": "병력 증원 요청",
        "請求增派單位": "병력 증원 요청",
        "请求增派装甲运兵车": "병력 수송 장갑차 증원 요청",
        "目前无法提供空中支援": "현재 공중 지원 불가",
        "目前無法提供空中支援": "현재 공중 지원 불가",
        "空中单位目前正在加油，暂时无法出动": "공중 지원 급유 중 · 출동 불가",
        "设置路障": "도로 차단 설치",
        "設置路障": "도로 차단 설치",
        "部署路障": "도로 차단 배치",
        "正在设置路障": "도로 차단 설치 중",
        "正在設置路障": "도로 차단 설치 중",
        "正在部署路障": "도로 차단 배치 중",
        "路障部署中": "도로 차단 배치 중",
        "路障设置完成": "도로 차단 완료",
        "路障設置完成": "도로 차단 완료",
        "实施交通封锁": "교통 차단 실시",
        "實施交通封鎖": "교통 차단 실시",
        "封闭道路": "도로 폐쇄",
        "封閉道路": "도로 폐쇄",
        "所有出警单位撤回": "전 출동 병력 철수 지시",
        "所有出警單位撤回": "전 출동 병력 철수 지시",
        "各單位撤回": "전 병력 철수 지시",
        "请求军方支援": "군 지원 요청",
        "需要军方支援": "군 지원 필요",
        "急需军方支援": "군 지원 긴급 요청",
        "現正派出军方支援": "군 지원 출동 중",
        "现正派出军方支援": "군 지원 출동 중",
        "请求狙击手支援": "저격수 지원 요청",
        "需要狙击手支援": "저격수 지원 필요",
        "急需狙击手支援": "저격수 지원 긴급 요청",
        "現正派出狙击手支援": "저격수 지원 출동 중",
        "现正派出狙击手支援": "저격수 지원 출동 중",
        "请求坦克支援": "전차 지원 요청",
        "需要坦克支援": "전차 지원 필요",
        "急需坦克支援": "전차 지원 긴급 요청",
        "現正派出坦克支援": "전차 지원 출동 중",
        "现正派出坦克支援": "전차 지원 출동 중",
        "请求海岸警卫队支援": "해안경비대 지원 요청",
        "需要海岸警卫队支援": "해안경비대 지원 필요",
        "急需海岸警卫队支援": "해안경비대 지원 긴급 요청",
        "現正派出海岸警卫队支援": "해안경비대 지원 출동 중",
        "现正派出海岸警卫队支援": "해안경비대 지원 출동 중",
        "请求空中支援": "공중 지원 요청",
        "需要空中支援": "공중 지원 필요",
        "急需空中支援": "공중 지원 긴급 요청",
        "現正派出空中支援": "공중 지원 출동 중",
        "现正派出空中支援": "공중 지원 출동 중",
        "请求战术支援": "전술팀 요청",
        "需要战术支援": "전술팀 필요",
        "急需战术支援": "전술팀 긴급 요청",
        "現正派出战术支援": "전술팀 출동 중",
        "现正派出战术支援": "전술팀 출동 중",
        "请求特警支援": "SWAT 요청",
        "需要特警支援": "SWAT 필요",
        "急需特警支援": "SWAT 긴급 요청",
        "現正派出特警支援": "SWAT 출동 중",
        "现正派出特警支援": "SWAT 출동 중",
        "需要支援": "지원 병력 필요",
        "急需支援": "지원 병력 긴급 요청",
        "現正派出支援": "지원 병력 출동 중",
        "现正派出支援": "지원 병력 출동 중",
        "正在赶来": "이동 중",
        "正在趕來": "이동 중",
        "现正赶来": "이동 중",
        "現正趕來": "이동 중",
        "正在抵达": "현장 접근 중",
        "正在抵達": "현장 접근 중",
        "正在抵达现场": "현장 접근 중",
        "正在抵達現場": "현장 접근 중",
        "正在到达现场": "현장 접근 중",
        "正在到達現場": "현장 접근 중",
        "正抵达现场": "현장 접근 중",
        "正抵達現場": "현장 접근 중",
        "目前正在加油": "급유 중",
        "正在加油": "급유 중",
        "正在降落加油": "착륙 후 급유 중",
        "正在返回基地加油": "기지 복귀 후 급유 예정",
        "正在返回基地": "기지 복귀 중",
        "目前正在加油，暂时无法出动": "급유 중 · 출동 불가",
        "目前正在加油，暫時無法出動": "급유 중 · 출동 불가",
        "暂时无法出动": "일시 출동 불가",
        "暫時無法出動": "일시 출동 불가",
        "arriving on scene": "현장 접근 중",
        "refueling": "급유 중",
        "returning to base": "기지 복귀 중",
        "空中单位正在赶来": "공중 지원 이동 중",
        "空中单位正在趕來": "공중 지원 이동 중",
        "空中单位现正赶来": "공중 지원 이동 중",
        "空中单位現正趕來": "공중 지원 이동 중",
        "空中单位正在前往": "공중 지원 이동 중",
        "空中单位正在抵达": "공중 지원 현장 접근 중",
        "空中单位正在抵達": "공중 지원 현장 접근 중",
        "空中单位正在抵达现场": "공중 지원 현장 접근 중",
        "空中单位正在抵達現場": "공중 지원 현장 접근 중",
        "空中单位正在到达现场": "공중 지원 현장 접근 중",
        "空中单位正在到達現場": "공중 지원 현장 접근 중",
        "空中单位正抵达现场": "공중 지원 현장 접근 중",
        "空中单位正抵達現場": "공중 지원 현장 접근 중",
        "空中单位已到达现场": "공중 지원 현장 도착",
        "空中单位已到達現場": "공중 지원 현장 도착",
        "空中单位已抵达现场": "공중 지원 현장 도착",
        "空中单位已抵達現場": "공중 지원 현장 도착",
        "空中单位已到场": "공중 지원 현장 도착",
        "空中单位已到場": "공중 지원 현장 도착",
        "空中单位目前正在加油": "공중 지원 급유 중",
        "空中单位正在加油": "공중 지원 급유 중",
        "空中单位正在降落加油": "공중 지원 착륙 후 급유 중",
        "空中单位正在返回基地加油": "공중 지원 기지 복귀 후 급유 예정",
        "空中单位正在返回基地": "공중 지원 기지 복귀 중",
        "空中单位目前正在加油，暫時無法出動": "공중 지원 급유 중 · 출동 불가",
        "空中单位撤回": "공중 지원 철수 지시",
        "空中单位正在撤回": "공중 지원 철수 중",
        "空中单位已撤回": "공중 지원 철수 완료",
        "空中单位已派遣": "공중 지원 출동 지시",
        "空中单位正在部署": "공중 지원 배치 중",
        "空中单位待命": "공중 지원 대기",
        "空中单位暂时无法出动": "공중 지원 일시 출동 불가",
        "空中单位暫時無法出動": "공중 지원 일시 출동 불가",
        "空中單位正在赶来": "공중 지원 이동 중",
        "空中單位正在趕來": "공중 지원 이동 중",
        "空中單位现正赶来": "공중 지원 이동 중",
        "空中單位現正趕來": "공중 지원 이동 중",
        "空中單位正在前往": "공중 지원 이동 중",
        "空中單位正在抵达": "공중 지원 현장 접근 중",
        "空中單位正在抵達": "공중 지원 현장 접근 중",
        "空中單位正在抵达现场": "공중 지원 현장 접근 중",
        "空中單位正在抵達現場": "공중 지원 현장 접근 중",
        "空中單位正在到达现场": "공중 지원 현장 접근 중",
        "空中單位正在到達現場": "공중 지원 현장 접근 중",
        "空中單位正抵达现场": "공중 지원 현장 접근 중",
        "空中單位正抵達現場": "공중 지원 현장 접근 중",
        "空中單位已到达现场": "공중 지원 현장 도착",
        "空中單位已到達現場": "공중 지원 현장 도착",
        "空中單位已抵达现场": "공중 지원 현장 도착",
        "空中單位已抵達現場": "공중 지원 현장 도착",
        "空中單位已到场": "공중 지원 현장 도착",
        "空中單位已到場": "공중 지원 현장 도착",
        "空中單位目前正在加油": "공중 지원 급유 중",
        "空中單位正在加油": "공중 지원 급유 중",
        "空中單位正在降落加油": "공중 지원 착륙 후 급유 중",
        "空中單位正在返回基地加油": "공중 지원 기지 복귀 후 급유 예정",
        "空中單位正在返回基地": "공중 지원 기지 복귀 중",
        "空中單位目前正在加油，暂时无法出动": "공중 지원 급유 중 · 출동 불가",
        "空中單位目前正在加油，暫時無法出動": "공중 지원 급유 중 · 출동 불가",
        "空中單位撤回": "공중 지원 철수 지시",
        "空中單位正在撤回": "공중 지원 철수 중",
        "空中單位已撤回": "공중 지원 철수 완료",
        "空中單位已派遣": "공중 지원 출동 지시",
        "空中單位正在部署": "공중 지원 배치 중",
        "空中單位待命": "공중 지원 대기",
        "空中單位暂时无法出动": "공중 지원 일시 출동 불가",
        "空中單位暫時無法出動": "공중 지원 일시 출동 불가",
        "空中支援正在赶来": "공중 지원 이동 중",
        "空中支援正在趕來": "공중 지원 이동 중",
        "空中支援现正赶来": "공중 지원 이동 중",
        "空中支援現正趕來": "공중 지원 이동 중",
        "空中支援正在前往": "공중 지원 이동 중",
        "空中支援正在抵达": "공중 지원 현장 접근 중",
        "空中支援正在抵達": "공중 지원 현장 접근 중",
        "空中支援正在抵达现场": "공중 지원 현장 접근 중",
        "空中支援正在抵達現場": "공중 지원 현장 접근 중",
        "空中支援正在到达现场": "공중 지원 현장 접근 중",
        "空中支援正在到達現場": "공중 지원 현장 접근 중",
        "空中支援正抵达现场": "공중 지원 현장 접근 중",
        "空中支援正抵達現場": "공중 지원 현장 접근 중",
        "空中支援已到达现场": "공중 지원 현장 도착",
        "空中支援已到達現場": "공중 지원 현장 도착",
        "空中支援已抵达现场": "공중 지원 현장 도착",
        "空中支援已抵達現場": "공중 지원 현장 도착",
        "空中支援已到场": "공중 지원 현장 도착",
        "空中支援已到場": "공중 지원 현장 도착",
        "空中支援目前正在加油": "공중 지원 급유 중",
        "空中支援正在加油": "공중 지원 급유 중",
        "空中支援正在降落加油": "공중 지원 착륙 후 급유 중",
        "空中支援正在返回基地加油": "공중 지원 기지 복귀 후 급유 예정",
        "空中支援正在返回基地": "공중 지원 기지 복귀 중",
        "空中支援目前正在加油，暂时无法出动": "공중 지원 급유 중 · 출동 불가",
        "空中支援目前正在加油，暫時無法出動": "공중 지원 급유 중 · 출동 불가",
        "空中支援撤回": "공중 지원 철수 지시",
        "空中支援正在撤回": "공중 지원 철수 중",
        "空中支援已撤回": "공중 지원 철수 완료",
        "空中支援已派遣": "공중 지원 출동 지시",
        "空中支援正在部署": "공중 지원 배치 중",
        "空中支援待命": "공중 지원 대기",
        "空中支援暂时无法出动": "공중 지원 일시 출동 불가",
        "空中支援暫時無法出動": "공중 지원 일시 출동 불가",
        "空中一号正在赶来": "항공 1호 이동 중",
        "空中一号正在趕來": "항공 1호 이동 중",
        "空中一号现正赶来": "항공 1호 이동 중",
        "空中一号現正趕來": "항공 1호 이동 중",
        "空中一号正在前往": "항공 1호 이동 중",
        "空中一号正在抵达": "항공 1호 현장 접근 중",
        "空中一号正在抵達": "항공 1호 현장 접근 중",
        "空中一号正在抵达现场": "항공 1호 현장 접근 중",
        "空中一号正在抵達現場": "항공 1호 현장 접근 중",
        "空中一号正在到达现场": "항공 1호 현장 접근 중",
        "空中一号正在到達現場": "항공 1호 현장 접근 중",
        "空中一号正抵达现场": "항공 1호 현장 접근 중",
        "空中一号正抵達現場": "항공 1호 현장 접근 중",
        "空中一号已到達現場": "항공 1호 현장 도착",
        "空中一号已抵达现场": "항공 1호 현장 도착",
        "空中一号已抵達現場": "항공 1호 현장 도착",
        "空中一号已到场": "항공 1호 현장 도착",
        "空中一号已到場": "항공 1호 현장 도착",
        "空中一号目前正在加油": "항공 1호 급유 중",
        "空中一号正在加油": "항공 1호 급유 중",
        "空中一号正在降落加油": "항공 1호 착륙 후 급유 중",
        "空中一号正在返回基地加油": "항공 1호 기지 복귀 후 급유 예정",
        "空中一号正在返回基地": "항공 1호 기지 복귀 중",
        "空中一号目前正在加油，暂时无法出动": "항공 1호 급유 중 · 출동 불가",
        "空中一号目前正在加油，暫時無法出動": "항공 1호 급유 중 · 출동 불가",
        "空中一号撤回": "항공 1호 철수 지시",
        "空中一号正在撤回": "항공 1호 철수 중",
        "空中一号已撤回": "항공 1호 철수 완료",
        "空中一号已派遣": "항공 1호 출동 지시",
        "空中一号正在部署": "항공 1호 배치 중",
        "空中一号待命": "항공 1호 대기",
        "空中一号暂时无法出动": "항공 1호 일시 출동 불가",
        "空中一号暫時無法出動": "항공 1호 일시 출동 불가",
        "空中二号正在赶来": "항공 2호 이동 중",
        "空中二号正在趕來": "항공 2호 이동 중",
        "空中二号现正赶来": "항공 2호 이동 중",
        "空中二号現正趕來": "항공 2호 이동 중",
        "空中二号正在前往": "항공 2호 이동 중",
        "空中二号正在抵达": "항공 2호 현장 접근 중",
        "空中二号正在抵達": "항공 2호 현장 접근 중",
        "空中二号正在抵达现场": "항공 2호 현장 접근 중",
        "空中二号正在抵達現場": "항공 2호 현장 접근 중",
        "空中二号正在到达现场": "항공 2호 현장 접근 중",
        "空中二号正在到達現場": "항공 2호 현장 접근 중",
        "空中二号正抵达现场": "항공 2호 현장 접근 중",
        "空中二号正抵達現場": "항공 2호 현장 접근 중",
        "空中二号已到達現場": "항공 2호 현장 도착",
        "空中二号已抵達現場": "항공 2호 현장 도착",
        "空中二号已到场": "항공 2호 현장 도착",
        "空中二号已到場": "항공 2호 현장 도착",
        "空中二号目前正在加油": "항공 2호 급유 중",
        "空中二号正在加油": "항공 2호 급유 중",
        "空中二号正在降落加油": "항공 2호 착륙 후 급유 중",
        "空中二号正在返回基地加油": "항공 2호 기지 복귀 후 급유 예정",
        "空中二号正在返回基地": "항공 2호 기지 복귀 중",
        "空中二号目前正在加油，暂时无法出动": "항공 2호 급유 중 · 출동 불가",
        "空中二号目前正在加油，暫時無法出動": "항공 2호 급유 중 · 출동 불가",
        "空中二号撤回": "항공 2호 철수 지시",
        "空中二号正在撤回": "항공 2호 철수 중",
        "空中二号已撤回": "항공 2호 철수 완료",
        "空中二号已派遣": "항공 2호 출동 지시",
        "空中二号正在部署": "항공 2호 배치 중",
        "空中二号待命": "항공 2호 대기",
        "空中二号暂时无法出动": "항공 2호 일시 출동 불가",
        "空中二号暫時無法出動": "항공 2호 일시 출동 불가",
        "空中一號正在赶来": "항공 1호 이동 중",
        "空中一號正在趕來": "항공 1호 이동 중",
        "空中一號现正赶来": "항공 1호 이동 중",
        "空中一號現正趕來": "항공 1호 이동 중",
        "空中一號正在前往": "항공 1호 이동 중",
        "空中一號正在抵达": "항공 1호 현장 접근 중",
        "空中一號正在抵達": "항공 1호 현장 접근 중",
        "空中一號正在抵达现场": "항공 1호 현장 접근 중",
        "空中一號正在抵達現場": "항공 1호 현장 접근 중",
        "空中一號正在到达现场": "항공 1호 현장 접근 중",
        "空中一號正在到達現場": "항공 1호 현장 접근 중",
        "空中一號正抵达现场": "항공 1호 현장 접근 중",
        "空中一號正抵達現場": "항공 1호 현장 접근 중",
        "空中一號已到达现场": "항공 1호 현장 도착",
        "空中一號已到達現場": "항공 1호 현장 도착",
        "空中一號已抵达现场": "항공 1호 현장 도착",
        "空中一號已抵達現場": "항공 1호 현장 도착",
        "空中一號已到场": "항공 1호 현장 도착",
        "空中一號已到場": "항공 1호 현장 도착",
        "空中一號目前正在加油": "항공 1호 급유 중",
        "空中一號正在加油": "항공 1호 급유 중",
        "空中一號正在降落加油": "항공 1호 착륙 후 급유 중",
        "空中一號正在返回基地加油": "항공 1호 기지 복귀 후 급유 예정",
        "空中一號正在返回基地": "항공 1호 기지 복귀 중",
        "空中一號目前正在加油，暂时无法出动": "항공 1호 급유 중 · 출동 불가",
        "空中一號目前正在加油，暫時無法出動": "항공 1호 급유 중 · 출동 불가",
        "空中一號撤回": "항공 1호 철수 지시",
        "空中一號正在撤回": "항공 1호 철수 중",
        "空中一號已撤回": "항공 1호 철수 완료",
        "空中一號已派遣": "항공 1호 출동 지시",
        "空中一號正在部署": "항공 1호 배치 중",
        "空中一號待命": "항공 1호 대기",
        "空中一號暂时无法出动": "항공 1호 일시 출동 불가",
        "空中一號暫時無法出動": "항공 1호 일시 출동 불가",
        "空中二號正在赶来": "항공 2호 이동 중",
        "空中二號正在趕來": "항공 2호 이동 중",
        "空中二號现正赶来": "항공 2호 이동 중",
        "空中二號現正趕來": "항공 2호 이동 중",
        "空中二號正在前往": "항공 2호 이동 중",
        "空中二號正在抵达": "항공 2호 현장 접근 중",
        "空中二號正在抵達": "항공 2호 현장 접근 중",
        "空中二號正在抵达现场": "항공 2호 현장 접근 중",
        "空中二號正在抵達現場": "항공 2호 현장 접근 중",
        "空中二號正在到达现场": "항공 2호 현장 접근 중",
        "空中二號正在到達現場": "항공 2호 현장 접근 중",
        "空中二號正抵达现场": "항공 2호 현장 접근 중",
        "空中二號正抵達現場": "항공 2호 현장 접근 중",
        "空中二號已到达现场": "항공 2호 현장 도착",
        "空中二號已到達現場": "항공 2호 현장 도착",
        "空中二號已抵达现场": "항공 2호 현장 도착",
        "空中二號已抵達現場": "항공 2호 현장 도착",
        "空中二號已到场": "항공 2호 현장 도착",
        "空中二號已到場": "항공 2호 현장 도착",
        "空中二號目前正在加油": "항공 2호 급유 중",
        "空中二號正在加油": "항공 2호 급유 중",
        "空中二號正在降落加油": "항공 2호 착륙 후 급유 중",
        "空中二號正在返回基地加油": "항공 2호 기지 복귀 후 급유 예정",
        "空中二號正在返回基地": "항공 2호 기지 복귀 중",
        "空中二號目前正在加油，暂时无法出动": "항공 2호 급유 중 · 출동 불가",
        "空中二號目前正在加油，暫時無法出動": "항공 2호 급유 중 · 출동 불가",
        "空中二號撤回": "항공 2호 철수 지시",
        "空中二號正在撤回": "항공 2호 철수 중",
        "空中二號已撤回": "항공 2호 철수 완료",
        "空中二號已派遣": "항공 2호 출동 지시",
        "空中二號正在部署": "항공 2호 배치 중",
        "空中二號待命": "항공 2호 대기",
        "空中二號暂时无法出动": "항공 2호 일시 출동 불가",
        "空中二號暫時無法出動": "항공 2호 일시 출동 불가",
        "战术单位正在赶来": "전술 병력 이동 중",
        "战术单位正在趕來": "전술 병력 이동 중",
        "战术单位现正赶来": "전술 병력 이동 중",
        "战术单位現正趕來": "전술 병력 이동 중",
        "战术单位正在前往": "전술 병력 이동 중",
        "战术单位正在抵达": "전술 병력 현장 접근 중",
        "战术单位正在抵達": "전술 병력 현장 접근 중",
        "战术单位正在抵达现场": "전술 병력 현장 접근 중",
        "战术单位正在抵達現場": "전술 병력 현장 접근 중",
        "战术单位正在到达现场": "전술 병력 현장 접근 중",
        "战术单位正在到達現場": "전술 병력 현장 접근 중",
        "战术单位正抵達現場": "전술 병력 현장 접근 중",
        "战术单位已到达现场": "전술 병력 현장 도착",
        "战术单位已到達現場": "전술 병력 현장 도착",
        "战术单位已抵达现场": "전술 병력 현장 도착",
        "战术单位已抵達現場": "전술 병력 현장 도착",
        "战术单位已到场": "전술 병력 현장 도착",
        "战术单位已到場": "전술 병력 현장 도착",
        "战术单位目前正在加油": "전술 병력 급유 중",
        "战术单位正在加油": "전술 병력 급유 중",
        "战术单位正在降落加油": "전술 병력 착륙 후 급유 중",
        "战术单位正在返回基地加油": "전술 병력 기지 복귀 후 급유 예정",
        "战术单位正在返回基地": "전술 병력 기지 복귀 중",
        "战术单位目前正在加油，暂时无法出动": "전술 병력 급유 중 · 출동 불가",
        "战术单位目前正在加油，暫時無法出動": "전술 병력 급유 중 · 출동 불가",
        "战术单位撤回": "전술 병력 철수 지시",
        "战术单位正在撤回": "전술 병력 철수 중",
        "战术单位已撤回": "전술 병력 철수 완료",
        "战术单位已派遣": "전술 병력 출동 지시",
        "战术单位正在部署": "전술 병력 배치 중",
        "战术单位待命": "전술 병력 대기",
        "战术单位暂时无法出动": "전술 병력 일시 출동 불가",
        "战术单位暫時無法出動": "전술 병력 일시 출동 불가",
        "戰術單位正在赶来": "전술 병력 이동 중",
        "戰術單位正在趕來": "전술 병력 이동 중",
        "戰術單位现正赶来": "전술 병력 이동 중",
        "戰術單位現正趕來": "전술 병력 이동 중",
        "戰術單位正在前往": "전술 병력 이동 중",
        "戰術單位正在抵达": "전술 병력 현장 접근 중",
        "戰術單位正在抵達": "전술 병력 현장 접근 중",
        "戰術單位正在抵达现场": "전술 병력 현장 접근 중",
        "戰術單位正在抵達現場": "전술 병력 현장 접근 중",
        "戰術單位正在到达现场": "전술 병력 현장 접근 중",
        "戰術單位正在到達現場": "전술 병력 현장 접근 중",
        "戰術單位正抵达现场": "전술 병력 현장 접근 중",
        "戰術單位正抵達現場": "전술 병력 현장 접근 중",
        "戰術單位已到达现场": "전술 병력 현장 도착",
        "戰術單位已到達現場": "전술 병력 현장 도착",
        "戰術單位已抵达现场": "전술 병력 현장 도착",
        "戰術單位已抵達現場": "전술 병력 현장 도착",
        "戰術單位已到场": "전술 병력 현장 도착",
        "戰術單位已到場": "전술 병력 현장 도착",
        "戰術單位目前正在加油": "전술 병력 급유 중",
        "戰術單位正在加油": "전술 병력 급유 중",
        "戰術單位正在降落加油": "전술 병력 착륙 후 급유 중",
        "戰術單位正在返回基地加油": "전술 병력 기지 복귀 후 급유 예정",
        "戰術單位正在返回基地": "전술 병력 기지 복귀 중",
        "戰術單位目前正在加油，暂时无法出动": "전술 병력 급유 중 · 출동 불가",
        "戰術單位目前正在加油，暫時無法出動": "전술 병력 급유 중 · 출동 불가",
        "戰術單位撤回": "전술 병력 철수 지시",
        "戰術單位正在撤回": "전술 병력 철수 중",
        "戰術單位已撤回": "전술 병력 철수 완료",
        "戰術單位已派遣": "전술 병력 출동 지시",
        "戰術單位正在部署": "전술 병력 배치 중",
        "戰術單位待命": "전술 병력 대기",
        "戰術單位暂时无法出动": "전술 병력 일시 출동 불가",
        "戰術單位暫時無法出動": "전술 병력 일시 출동 불가",
        "战术支援正在赶来": "전술팀 이동 중",
        "战术支援正在趕來": "전술팀 이동 중",
        "战术支援现正赶来": "전술팀 이동 중",
        "战术支援現正趕來": "전술팀 이동 중",
        "战术支援正在前往": "전술팀 이동 중",
        "战术支援正在抵达": "전술팀 현장 접근 중",
        "战术支援正在抵達": "전술팀 현장 접근 중",
        "战术支援正在抵达现场": "전술팀 현장 접근 중",
        "战术支援正在抵達現場": "전술팀 현장 접근 중",
        "战术支援正在到达现场": "전술팀 현장 접근 중",
        "战术支援正在到達現場": "전술팀 현장 접근 중",
        "战术支援正抵达现场": "전술팀 현장 접근 중",
        "战术支援正抵達現場": "전술팀 현장 접근 중",
        "战术支援已到达现场": "전술팀 현장 도착",
        "战术支援已到達現場": "전술팀 현장 도착",
        "战术支援已抵达现场": "전술팀 현장 도착",
        "战术支援已抵達現場": "전술팀 현장 도착",
        "战术支援已到场": "전술팀 현장 도착",
        "战术支援已到場": "전술팀 현장 도착",
        "战术支援目前正在加油": "전술팀 급유 중",
        "战术支援正在加油": "전술팀 급유 중",
        "战术支援正在降落加油": "전술팀 착륙 후 급유 중",
        "战术支援正在返回基地加油": "전술팀 기지 복귀 후 급유 예정",
        "战术支援正在返回基地": "전술팀 기지 복귀 중",
        "战术支援目前正在加油，暂时无法出动": "전술팀 급유 중 · 출동 불가",
        "战术支援目前正在加油，暫時無法出動": "전술팀 급유 중 · 출동 불가",
        "战术支援撤回": "전술팀 철수 지시",
        "战术支援正在撤回": "전술팀 철수 중",
        "战术支援已撤回": "전술팀 철수 완료",
        "战术支援已派遣": "전술팀 출동 지시",
        "战术支援正在部署": "전술팀 배치 중",
        "战术支援待命": "전술팀 대기",
        "战术支援暂时无法出动": "전술팀 일시 출동 불가",
        "战术支援暫時無法出動": "전술팀 일시 출동 불가",
        "戰術支援正在赶来": "전술팀 이동 중",
        "戰術支援正在趕來": "전술팀 이동 중",
        "戰術支援现正赶来": "전술팀 이동 중",
        "戰術支援現正趕來": "전술팀 이동 중",
        "戰術支援正在前往": "전술팀 이동 중",
        "戰術支援正在抵达": "전술팀 현장 접근 중",
        "戰術支援正在抵達": "전술팀 현장 접근 중",
        "戰術支援正在抵达现场": "전술팀 현장 접근 중",
        "戰術支援正在抵達現場": "전술팀 현장 접근 중",
        "戰術支援正在到达现场": "전술팀 현장 접근 중",
        "戰術支援正在到達現場": "전술팀 현장 접근 중",
        "戰術支援正抵达现场": "전술팀 현장 접근 중",
        "戰術支援正抵達現場": "전술팀 현장 접근 중",
        "戰術支援已到达现场": "전술팀 현장 도착",
        "戰術支援已到達現場": "전술팀 현장 도착",
        "戰術支援已抵达现场": "전술팀 현장 도착",
        "戰術支援已抵達現場": "전술팀 현장 도착",
        "戰術支援已到场": "전술팀 현장 도착",
        "戰術支援已到場": "전술팀 현장 도착",
        "戰術支援目前正在加油": "전술팀 급유 중",
        "戰術支援正在加油": "전술팀 급유 중",
        "戰術支援正在降落加油": "전술팀 착륙 후 급유 중",
        "戰術支援正在返回基地加油": "전술팀 기지 복귀 후 급유 예정",
        "戰術支援正在返回基地": "전술팀 기지 복귀 중",
        "戰術支援目前正在加油，暂时无法出动": "전술팀 급유 중 · 출동 불가",
        "戰術支援目前正在加油，暫時無法出動": "전술팀 급유 중 · 출동 불가",
        "戰術支援撤回": "전술팀 철수 지시",
        "戰術支援正在撤回": "전술팀 철수 중",
        "戰術支援已撤回": "전술팀 철수 완료",
        "戰術支援已派遣": "전술팀 출동 지시",
        "戰術支援正在部署": "전술팀 배치 중",
        "戰術支援待命": "전술팀 대기",
        "戰術支援暂时无法出动": "전술팀 일시 출동 불가",
        "戰術支援暫時無法出動": "전술팀 일시 출동 불가",
        "特警正在赶来": "SWAT 이동 중",
        "特警正在趕來": "SWAT 이동 중",
        "特警现正赶来": "SWAT 이동 중",
        "特警現正趕來": "SWAT 이동 중",
        "特警正在前往": "SWAT 이동 중",
        "特警正在抵达": "SWAT 현장 접근 중",
        "特警正在抵達": "SWAT 현장 접근 중",
        "特警正在抵达现场": "SWAT 현장 접근 중",
        "特警正在抵達現場": "SWAT 현장 접근 중",
        "特警正在到达现场": "SWAT 현장 접근 중",
        "特警正在到達現場": "SWAT 현장 접근 중",
        "特警正抵达现场": "SWAT 현장 접근 중",
        "特警正抵達現場": "SWAT 현장 접근 중",
        "特警已到达现场": "SWAT 현장 도착",
        "特警已到達現場": "SWAT 현장 도착",
        "特警已抵达现场": "SWAT 현장 도착",
        "特警已抵達現場": "SWAT 현장 도착",
        "特警已到場": "SWAT 현장 도착",
        "特警目前正在加油": "SWAT 급유 중",
        "特警正在加油": "SWAT 급유 중",
        "特警正在降落加油": "SWAT 착륙 후 급유 중",
        "特警正在返回基地加油": "SWAT 기지 복귀 후 급유 예정",
        "特警正在返回基地": "SWAT 기지 복귀 중",
        "特警目前正在加油，暂时无法出动": "SWAT 급유 중 · 출동 불가",
        "特警目前正在加油，暫時無法出動": "SWAT 급유 중 · 출동 불가",
        "特警撤回": "SWAT 철수 지시",
        "特警正在撤回": "SWAT 철수 중",
        "特警已撤回": "SWAT 철수 완료",
        "特警已派遣": "SWAT 출동 지시",
        "特警正在部署": "SWAT 배치 중",
        "特警待命": "SWAT 대기",
        "特警暂时无法出动": "SWAT 일시 출동 불가",
        "特警暫時無法出動": "SWAT 일시 출동 불가",
        "特警单位正在赶来": "SWAT 이동 중",
        "特警单位正在趕來": "SWAT 이동 중",
        "特警单位现正赶来": "SWAT 이동 중",
        "特警单位現正趕來": "SWAT 이동 중",
        "特警单位正在前往": "SWAT 이동 중",
        "特警单位正在抵达": "SWAT 현장 접근 중",
        "特警单位正在抵達": "SWAT 현장 접근 중",
        "特警单位正在抵达现场": "SWAT 현장 접근 중",
        "特警单位正在抵達現場": "SWAT 현장 접근 중",
        "特警单位正在到達現場": "SWAT 현장 접근 중",
        "特警单位正抵达现场": "SWAT 현장 접근 중",
        "特警单位正抵達現場": "SWAT 현장 접근 중",
        "特警单位已到达现场": "SWAT 현장 도착",
        "特警单位已到達現場": "SWAT 현장 도착",
        "特警单位已抵达现场": "SWAT 현장 도착",
        "特警单位已抵達現場": "SWAT 현장 도착",
        "特警单位已到场": "SWAT 현장 도착",
        "特警单位已到場": "SWAT 현장 도착",
        "特警单位目前正在加油": "SWAT 급유 중",
        "特警单位正在加油": "SWAT 급유 중",
        "特警单位正在降落加油": "SWAT 착륙 후 급유 중",
        "特警单位正在返回基地加油": "SWAT 기지 복귀 후 급유 예정",
        "特警单位正在返回基地": "SWAT 기지 복귀 중",
        "特警单位目前正在加油，暂时无法出动": "SWAT 급유 중 · 출동 불가",
        "特警单位目前正在加油，暫時無法出動": "SWAT 급유 중 · 출동 불가",
        "特警单位撤回": "SWAT 철수 지시",
        "特警单位正在撤回": "SWAT 철수 중",
        "特警单位已撤回": "SWAT 철수 완료",
        "特警单位已派遣": "SWAT 출동 지시",
        "特警单位正在部署": "SWAT 배치 중",
        "特警单位待命": "SWAT 대기",
        "特警单位暂时无法出动": "SWAT 일시 출동 불가",
        "特警单位暫時無法出動": "SWAT 일시 출동 불가",
        "特警單位正在赶来": "SWAT 이동 중",
        "特警單位正在趕來": "SWAT 이동 중",
        "特警單位现正赶来": "SWAT 이동 중",
        "特警單位現正趕來": "SWAT 이동 중",
        "特警單位正在前往": "SWAT 이동 중",
        "特警單位正在抵达": "SWAT 현장 접근 중",
        "特警單位正在抵達": "SWAT 현장 접근 중",
        "特警單位正在抵达现场": "SWAT 현장 접근 중",
        "特警單位正在抵達現場": "SWAT 현장 접근 중",
        "特警單位正在到达现场": "SWAT 현장 접근 중",
        "特警單位正抵达现场": "SWAT 현장 접근 중",
        "特警單位正抵達現場": "SWAT 현장 접근 중",
        "特警單位已到达现场": "SWAT 현장 도착",
        "特警單位已到達現場": "SWAT 현장 도착",
        "特警單位已抵达现场": "SWAT 현장 도착",
        "特警單位已抵達現場": "SWAT 현장 도착",
        "特警單位已到场": "SWAT 현장 도착",
        "特警單位已到場": "SWAT 현장 도착",
        "特警單位目前正在加油": "SWAT 급유 중",
        "特警單位正在加油": "SWAT 급유 중",
        "特警單位正在降落加油": "SWAT 착륙 후 급유 중",
        "特警單位正在返回基地加油": "SWAT 기지 복귀 후 급유 예정",
        "特警單位正在返回基地": "SWAT 기지 복귀 중",
        "特警單位目前正在加油，暂时无法出动": "SWAT 급유 중 · 출동 불가",
        "特警單位目前正在加油，暫時無法出動": "SWAT 급유 중 · 출동 불가",
        "特警單位撤回": "SWAT 철수 지시",
        "特警單位正在撤回": "SWAT 철수 중",
        "特警單位已撤回": "SWAT 철수 완료",
        "特警單位已派遣": "SWAT 출동 지시",
        "特警單位正在部署": "SWAT 배치 중",
        "特警單位待命": "SWAT 대기",
        "特警單位暂时无法出动": "SWAT 일시 출동 불가",
        "特警單位暫時無法出動": "SWAT 일시 출동 불가",
        "特警支援正在赶来": "SWAT 이동 중",
        "特警支援正在趕來": "SWAT 이동 중",
        "特警支援现正赶来": "SWAT 이동 중",
        "特警支援現正趕來": "SWAT 이동 중",
        "特警支援正在前往": "SWAT 이동 중",
        "特警支援正在抵达": "SWAT 현장 접근 중",
        "特警支援正在抵達": "SWAT 현장 접근 중",
        "特警支援正在抵达现场": "SWAT 현장 접근 중",
        "特警支援正在抵達現場": "SWAT 현장 접근 중",
        "特警支援正在到达现场": "SWAT 현장 접근 중",
        "特警支援正在到達現場": "SWAT 현장 접근 중",
        "特警支援正抵达现场": "SWAT 현장 접근 중",
        "特警支援正抵達現場": "SWAT 현장 접근 중",
        "特警支援已到达现场": "SWAT 현장 도착",
        "特警支援已到達現場": "SWAT 현장 도착",
        "特警支援已抵达现场": "SWAT 현장 도착",
        "特警支援已抵達現場": "SWAT 현장 도착",
        "特警支援已到场": "SWAT 현장 도착",
        "特警支援已到場": "SWAT 현장 도착",
        "特警支援目前正在加油": "SWAT 급유 중",
        "特警支援正在加油": "SWAT 급유 중",
        "特警支援正在降落加油": "SWAT 착륙 후 급유 중",
        "特警支援正在返回基地加油": "SWAT 기지 복귀 후 급유 예정",
        "特警支援正在返回基地": "SWAT 기지 복귀 중",
        "特警支援目前正在加油，暂时无法出动": "SWAT 급유 중 · 출동 불가",
        "特警支援目前正在加油，暫時無法出動": "SWAT 급유 중 · 출동 불가",
        "特警支援撤回": "SWAT 철수 지시",
        "特警支援正在撤回": "SWAT 철수 중",
        "特警支援已撤回": "SWAT 철수 완료",
        "特警支援已派遣": "SWAT 출동 지시",
        "特警支援正在部署": "SWAT 배치 중",
        "特警支援待命": "SWAT 대기",
        "特警支援暂时无法出动": "SWAT 일시 출동 불가",
        "特警支援暫時無法出動": "SWAT 일시 출동 불가",
        "国安局正在赶来": "국가안보국 이동 중",
        "国安局正在趕來": "국가안보국 이동 중",
        "国安局现正赶来": "국가안보국 이동 중",
        "国安局現正趕來": "국가안보국 이동 중",
        "国安局正在前往": "국가안보국 이동 중",
        "国安局正在抵达": "국가안보국 현장 접근 중",
        "国安局正在抵達": "국가안보국 현장 접근 중",
        "国安局正在抵达现场": "국가안보국 현장 접근 중",
        "国安局正在抵達現場": "국가안보국 현장 접근 중",
        "国安局正在到达现场": "국가안보국 현장 접근 중",
        "国安局正在到達現場": "국가안보국 현장 접근 중",
        "国安局正抵达现场": "국가안보국 현장 접근 중",
        "国安局正抵達現場": "국가안보국 현장 접근 중",
        "国安局已到达现场": "국가안보국 현장 도착",
        "国安局已到達現場": "국가안보국 현장 도착",
        "国安局已抵达现场": "국가안보국 현장 도착",
        "国安局已抵達現場": "국가안보국 현장 도착",
        "国安局已到场": "국가안보국 현장 도착",
        "国安局已到場": "국가안보국 현장 도착",
        "国安局目前正在加油": "국가안보국 급유 중",
        "国安局正在加油": "국가안보국 급유 중",
        "国安局正在降落加油": "국가안보국 착륙 후 급유 중",
        "国安局正在返回基地加油": "국가안보국 기지 복귀 후 급유 예정",
        "国安局正在返回基地": "국가안보국 기지 복귀 중",
        "国安局目前正在加油，暂时无法出动": "국가안보국 급유 중 · 출동 불가",
        "国安局目前正在加油，暫時無法出動": "국가안보국 급유 중 · 출동 불가",
        "国安局撤回": "국가안보국 철수 지시",
        "国安局正在撤回": "국가안보국 철수 중",
        "国安局已撤回": "국가안보국 철수 완료",
        "国安局已派遣": "국가안보국 출동 지시",
        "国安局正在部署": "국가안보국 배치 중",
        "国安局待命": "국가안보국 대기",
        "国安局暂时无法出动": "국가안보국 일시 출동 불가",
        "国安局暫時無法出動": "국가안보국 일시 출동 불가",
        "國安局正在赶来": "국가안보국 이동 중",
        "國安局正在趕來": "국가안보국 이동 중",
        "國安局现正赶来": "국가안보국 이동 중",
        "國安局現正趕來": "국가안보국 이동 중",
        "國安局正在前往": "국가안보국 이동 중",
        "國安局正在抵达": "국가안보국 현장 접근 중",
        "國安局正在抵達": "국가안보국 현장 접근 중",
        "國安局正在抵达现场": "국가안보국 현장 접근 중",
        "國安局正在抵達現場": "국가안보국 현장 접근 중",
        "國安局正在到达现场": "국가안보국 현장 접근 중",
        "國安局正在到達現場": "국가안보국 현장 접근 중",
        "國安局正抵达现场": "국가안보국 현장 접근 중",
        "國安局正抵達現場": "국가안보국 현장 접근 중",
        "國安局已到达现场": "국가안보국 현장 도착",
        "國安局已到達現場": "국가안보국 현장 도착",
        "國安局已抵达现场": "국가안보국 현장 도착",
        "國安局已抵達現場": "국가안보국 현장 도착",
        "國安局已到场": "국가안보국 현장 도착",
        "國安局已到場": "국가안보국 현장 도착",
        "國安局目前正在加油": "국가안보국 급유 중",
        "國安局正在加油": "국가안보국 급유 중",
        "國安局正在降落加油": "국가안보국 착륙 후 급유 중",
        "國安局正在返回基地加油": "국가안보국 기지 복귀 후 급유 예정",
        "國安局正在返回基地": "국가안보국 기지 복귀 중",
        "國安局目前正在加油，暂时无法出动": "국가안보국 급유 중 · 출동 불가",
        "國安局目前正在加油，暫時無法出動": "국가안보국 급유 중 · 출동 불가",
        "國安局撤回": "국가안보국 철수 지시",
        "國安局正在撤回": "국가안보국 철수 중",
        "國安局已撤回": "국가안보국 철수 완료",
        "國安局已派遣": "국가안보국 출동 지시",
        "國安局正在部署": "국가안보국 배치 중",
        "國安局待命": "국가안보국 대기",
        "國安局暂时无法出动": "국가안보국 일시 출동 불가",
        "國安局暫時無法出動": "국가안보국 일시 출동 불가",
        "支援正在赶来": "지원 병력 이동 중",
        "支援正在趕來": "지원 병력 이동 중",
        "支援现正赶来": "지원 병력 이동 중",
        "支援現正趕來": "지원 병력 이동 중",
        "支援正在前往": "지원 병력 이동 중",
        "支援正在抵达": "지원 병력 현장 접근 중",
        "支援正在抵達": "지원 병력 현장 접근 중",
        "支援正在抵达现场": "지원 병력 현장 접근 중",
        "支援正在抵達現場": "지원 병력 현장 접근 중",
        "支援正在到达现场": "지원 병력 현장 접근 중",
        "支援正在到達現場": "지원 병력 현장 접근 중",
        "支援正抵达现场": "지원 병력 현장 접근 중",
        "支援正抵達現場": "지원 병력 현장 접근 중",
        "支援已到达现场": "지원 병력 현장 도착",
        "支援已到達現場": "지원 병력 현장 도착",
        "支援已抵达现场": "지원 병력 현장 도착",
        "支援已抵達現場": "지원 병력 현장 도착",
        "支援已到场": "지원 병력 현장 도착",
        "支援已到場": "지원 병력 현장 도착",
        "支援目前正在加油": "지원 병력 급유 중",
        "支援正在加油": "지원 병력 급유 중",
        "支援正在降落加油": "지원 병력 착륙 후 급유 중",
        "支援正在返回基地加油": "지원 병력 기지 복귀 후 급유 예정",
        "支援正在返回基地": "지원 병력 기지 복귀 중",
        "支援目前正在加油，暂时无法出动": "지원 병력 급유 중 · 출동 불가",
        "支援目前正在加油，暫時無法出動": "지원 병력 급유 중 · 출동 불가",
        "支援撤回": "지원 병력 철수 지시",
        "支援正在撤回": "지원 병력 철수 중",
        "支援已撤回": "지원 병력 철수 완료",
        "支援已派遣": "지원 병력 출동 지시",
        "支援正在部署": "지원 병력 배치 중",
        "支援待命": "지원 병력 대기",
        "支援暂时无法出动": "지원 병력 일시 출동 불가",
        "支援暫時無法出動": "지원 병력 일시 출동 불가",
        "支援单位正在赶来": "지원 병력 이동 중",
        "支援单位正在趕來": "지원 병력 이동 중",
        "支援单位现正赶来": "지원 병력 이동 중",
        "支援单位現正趕來": "지원 병력 이동 중",
        "支援单位正在前往": "지원 병력 이동 중",
        "支援单位正在抵达": "지원 병력 현장 접근 중",
        "支援单位正在抵達": "지원 병력 현장 접근 중",
        "支援单位正在抵达现场": "지원 병력 현장 접근 중",
        "支援单位正在抵達現場": "지원 병력 현장 접근 중",
        "支援单位正在到达现场": "지원 병력 현장 접근 중",
        "支援单位正在到達現場": "지원 병력 현장 접근 중",
        "支援单位正抵达现场": "지원 병력 현장 접근 중",
        "支援单位正抵達現場": "지원 병력 현장 접근 중",
        "支援单位已到达现场": "지원 병력 현장 도착",
        "支援单位已到達現場": "지원 병력 현장 도착",
        "支援单位已抵达现场": "지원 병력 현장 도착",
        "支援单位已抵達現場": "지원 병력 현장 도착",
        "支援单位已到场": "지원 병력 현장 도착",
        "支援单位已到場": "지원 병력 현장 도착",
        "支援单位目前正在加油": "지원 병력 급유 중",
        "支援单位正在加油": "지원 병력 급유 중",
        "支援单位正在降落加油": "지원 병력 착륙 후 급유 중",
        "支援单位正在返回基地加油": "지원 병력 기지 복귀 후 급유 예정",
        "支援单位正在返回基地": "지원 병력 기지 복귀 중",
        "支援单位目前正在加油，暂时无法出动": "지원 병력 급유 중 · 출동 불가",
        "支援单位目前正在加油，暫時無法出動": "지원 병력 급유 중 · 출동 불가",
        "支援单位撤回": "지원 병력 철수 지시",
        "支援单位正在撤回": "지원 병력 철수 중",
        "支援单位已撤回": "지원 병력 철수 완료",
        "支援单位已派遣": "지원 병력 출동 지시",
        "支援单位正在部署": "지원 병력 배치 중",
        "支援单位待命": "지원 병력 대기",
        "支援单位暂时无法出动": "지원 병력 일시 출동 불가",
        "支援单位暫時無法出動": "지원 병력 일시 출동 불가",
        "支援單位正在赶来": "지원 병력 이동 중",
        "支援單位正在趕來": "지원 병력 이동 중",
        "支援單位现正赶来": "지원 병력 이동 중",
        "支援單位現正趕來": "지원 병력 이동 중",
        "支援單位正在前往": "지원 병력 이동 중",
        "支援單位正在抵达": "지원 병력 현장 접근 중",
        "支援單位正在抵達": "지원 병력 현장 접근 중",
        "支援單位正在抵达现场": "지원 병력 현장 접근 중",
        "支援單位正在抵達現場": "지원 병력 현장 접근 중",
        "支援單位正在到达现场": "지원 병력 현장 접근 중",
        "支援單位正在到達現場": "지원 병력 현장 접근 중",
        "支援單位正抵达现场": "지원 병력 현장 접근 중",
        "支援單位正抵達現場": "지원 병력 현장 접근 중",
        "支援單位已到达现场": "지원 병력 현장 도착",
        "支援單位已到達現場": "지원 병력 현장 도착",
        "支援單位已抵达现场": "지원 병력 현장 도착",
        "支援單位已抵達現場": "지원 병력 현장 도착",
        "支援單位已到场": "지원 병력 현장 도착",
        "支援單位已到場": "지원 병력 현장 도착",
        "支援單位目前正在加油": "지원 병력 급유 중",
        "支援單位正在加油": "지원 병력 급유 중",
        "支援單位正在降落加油": "지원 병력 착륙 후 급유 중",
        "支援單位正在返回基地加油": "지원 병력 기지 복귀 후 급유 예정",
        "支援單位正在返回基地": "지원 병력 기지 복귀 중",
        "支援單位目前正在加油，暂时无法出动": "지원 병력 급유 중 · 출동 불가",
        "支援單位目前正在加油，暫時無法出動": "지원 병력 급유 중 · 출동 불가",
        "支援單位撤回": "지원 병력 철수 지시",
        "支援單位正在撤回": "지원 병력 철수 중",
        "支援單位已撤回": "지원 병력 철수 완료",
        "支援單位已派遣": "지원 병력 출동 지시",
        "支援單位正在部署": "지원 병력 배치 중",
        "支援單位待命": "지원 병력 대기",
        "支援單位暂时无法出动": "지원 병력 일시 출동 불가",
        "支援單位暫時無法出動": "지원 병력 일시 출동 불가",
        "增援单位正在赶来": "지원 병력 이동 중",
        "增援单位正在趕來": "지원 병력 이동 중",
        "增援单位现正赶来": "지원 병력 이동 중",
        "增援单位現正趕來": "지원 병력 이동 중",
        "增援单位正在前往": "지원 병력 이동 중",
        "增援单位正在抵達": "지원 병력 현장 접근 중",
        "增援单位正在抵達現場": "지원 병력 현장 접근 중",
        "增援单位正在到达现场": "지원 병력 현장 접근 중",
        "增援单位正在到達現場": "지원 병력 현장 접근 중",
        "增援单位正抵达现场": "지원 병력 현장 접근 중",
        "增援单位正抵達現場": "지원 병력 현장 접근 중",
        "增援单位已到达现场": "지원 병력 현장 도착",
        "增援单位已到達現場": "지원 병력 현장 도착",
        "增援单位已抵达现场": "지원 병력 현장 도착",
        "增援单位已抵達現場": "지원 병력 현장 도착",
        "增援单位已到场": "지원 병력 현장 도착",
        "增援单位已到場": "지원 병력 현장 도착",
        "增援单位目前正在加油": "지원 병력 급유 중",
        "增援单位正在加油": "지원 병력 급유 중",
        "增援单位正在降落加油": "지원 병력 착륙 후 급유 중",
        "增援单位正在返回基地加油": "지원 병력 기지 복귀 후 급유 예정",
        "增援单位正在返回基地": "지원 병력 기지 복귀 중",
        "增援单位目前正在加油，暂时无法出动": "지원 병력 급유 중 · 출동 불가",
        "增援单位目前正在加油，暫時無法出動": "지원 병력 급유 중 · 출동 불가",
        "增援单位撤回": "지원 병력 철수 지시",
        "增援单位正在撤回": "지원 병력 철수 중",
        "增援单位已撤回": "지원 병력 철수 완료",
        "增援单位已派遣": "지원 병력 출동 지시",
        "增援单位正在部署": "지원 병력 배치 중",
        "增援单位待命": "지원 병력 대기",
        "增援单位暂时无法出动": "지원 병력 일시 출동 불가",
        "增援单位暫時無法出動": "지원 병력 일시 출동 불가",
        "增援單位正在赶来": "지원 병력 이동 중",
        "增援單位正在趕來": "지원 병력 이동 중",
        "增援單位现正赶来": "지원 병력 이동 중",
        "增援單位現正趕來": "지원 병력 이동 중",
        "增援單位正在前往": "지원 병력 이동 중",
        "增援單位正在抵达": "지원 병력 현장 접근 중",
        "增援單位正在抵達": "지원 병력 현장 접근 중",
        "增援單位正在抵达现场": "지원 병력 현장 접근 중",
        "增援單位正在到达现场": "지원 병력 현장 접근 중",
        "增援單位正在到達現場": "지원 병력 현장 접근 중",
        "增援單位正抵达现场": "지원 병력 현장 접근 중",
        "增援單位正抵達現場": "지원 병력 현장 접근 중",
        "增援單位已到达现场": "지원 병력 현장 도착",
        "增援單位已到達現場": "지원 병력 현장 도착",
        "增援單位已抵达现场": "지원 병력 현장 도착",
        "增援單位已抵達現場": "지원 병력 현장 도착",
        "增援單位已到场": "지원 병력 현장 도착",
        "增援單位已到場": "지원 병력 현장 도착",
        "增援單位目前正在加油": "지원 병력 급유 중",
        "增援單位正在加油": "지원 병력 급유 중",
        "增援單位正在降落加油": "지원 병력 착륙 후 급유 중",
        "增援單位正在返回基地加油": "지원 병력 기지 복귀 후 급유 예정",
        "增援單位正在返回基地": "지원 병력 기지 복귀 중",
        "增援單位目前正在加油，暂时无法出动": "지원 병력 급유 중 · 출동 불가",
        "增援單位目前正在加油，暫時無法出動": "지원 병력 급유 중 · 출동 불가",
        "增援單位撤回": "지원 병력 철수 지시",
        "增援單位正在撤回": "지원 병력 철수 중",
        "增援單位已撤回": "지원 병력 철수 완료",
        "增援單位已派遣": "지원 병력 출동 지시",
        "增援單位正在部署": "지원 병력 배치 중",
        "增援單位待命": "지원 병력 대기",
        "增援單位暂时无法出动": "지원 병력 일시 출동 불가",
        "增援單位暫時無法出動": "지원 병력 일시 출동 불가",
        "警犬单位正在赶来": "K9 경찰견 부대 이동 중",
        "警犬单位正在趕來": "K9 경찰견 부대 이동 중",
        "警犬单位现正赶来": "K9 경찰견 부대 이동 중",
        "警犬单位現正趕來": "K9 경찰견 부대 이동 중",
        "警犬单位正在前往": "K9 경찰견 부대 이동 중",
        "警犬单位正在抵达": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正在抵達": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正在抵达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正在抵達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正在到达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正在到達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正抵达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬单位正抵達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬单位已到达现场": "K9 경찰견 부대 현장 도착",
        "警犬单位已到達現場": "K9 경찰견 부대 현장 도착",
        "警犬单位已抵达现场": "K9 경찰견 부대 현장 도착",
        "警犬单位已抵達現場": "K9 경찰견 부대 현장 도착",
        "警犬单位已到场": "K9 경찰견 부대 현장 도착",
        "警犬单位已到場": "K9 경찰견 부대 현장 도착",
        "警犬单位目前正在加油": "K9 경찰견 부대 급유 중",
        "警犬单位正在加油": "K9 경찰견 부대 급유 중",
        "警犬单位正在降落加油": "K9 경찰견 부대 착륙 후 급유 중",
        "警犬单位正在返回基地加油": "K9 경찰견 부대 기지 복귀 후 급유 예정",
        "警犬单位正在返回基地": "K9 경찰견 부대 기지 복귀 중",
        "警犬单位目前正在加油，暂时无法出动": "K9 경찰견 부대 급유 중 · 출동 불가",
        "警犬单位目前正在加油，暫時無法出動": "K9 경찰견 부대 급유 중 · 출동 불가",
        "警犬单位撤回": "K9 경찰견 부대 철수 지시",
        "警犬单位正在撤回": "K9 경찰견 부대 철수 중",
        "警犬单位已撤回": "K9 경찰견 부대 철수 완료",
        "警犬单位已派遣": "K9 경찰견 부대 출동 지시",
        "警犬单位正在部署": "K9 경찰견 부대 배치 중",
        "警犬单位待命": "K9 경찰견 부대 대기",
        "警犬单位暂时无法出动": "K9 경찰견 부대 일시 출동 불가",
        "警犬单位暫時無法出動": "K9 경찰견 부대 일시 출동 불가",
        "警犬單位正在赶来": "K9 경찰견 부대 이동 중",
        "警犬單位正在趕來": "K9 경찰견 부대 이동 중",
        "警犬單位现正赶来": "K9 경찰견 부대 이동 중",
        "警犬單位現正趕來": "K9 경찰견 부대 이동 중",
        "警犬單位正在前往": "K9 경찰견 부대 이동 중",
        "警犬單位正在抵达": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正在抵達": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正在抵达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正在抵達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正在到达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正在到達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正抵达现场": "K9 경찰견 부대 현장 접근 중",
        "警犬單位正抵達現場": "K9 경찰견 부대 현장 접근 중",
        "警犬單位已到达现场": "K9 경찰견 부대 현장 도착",
        "警犬單位已到達現場": "K9 경찰견 부대 현장 도착",
        "警犬單位已抵达现场": "K9 경찰견 부대 현장 도착",
        "警犬單位已抵達現場": "K9 경찰견 부대 현장 도착",
        "警犬單位已到场": "K9 경찰견 부대 현장 도착",
        "警犬單位已到場": "K9 경찰견 부대 현장 도착",
        "警犬單位目前正在加油": "K9 경찰견 부대 급유 중",
        "警犬單位正在加油": "K9 경찰견 부대 급유 중",
        "警犬單位正在降落加油": "K9 경찰견 부대 착륙 후 급유 중",
        "警犬單位正在返回基地加油": "K9 경찰견 부대 기지 복귀 후 급유 예정",
        "警犬單位正在返回基地": "K9 경찰견 부대 기지 복귀 중",
        "警犬單位目前正在加油，暂时无法出动": "K9 경찰견 부대 급유 중 · 출동 불가",
        "警犬單位目前正在加油，暫時無法出動": "K9 경찰견 부대 급유 중 · 출동 불가",
        "警犬單位撤回": "K9 경찰견 부대 철수 지시",
        "警犬單位正在撤回": "K9 경찰견 부대 철수 중",
        "警犬單位已撤回": "K9 경찰견 부대 철수 완료",
        "警犬單位已派遣": "K9 경찰견 부대 출동 지시",
        "警犬單位正在部署": "K9 경찰견 부대 배치 중",
        "警犬單位待命": "K9 경찰견 부대 대기",
        "警犬單位暂时无法出动": "K9 경찰견 부대 일시 출동 불가",
        "警犬單位暫時無法出動": "K9 경찰견 부대 일시 출동 불가",
        "海岸警卫队正在赶来": "해안경비대 이동 중",
        "海岸警卫队正在趕來": "해안경비대 이동 중",
        "海岸警卫队现正赶来": "해안경비대 이동 중",
        "海岸警卫队現正趕來": "해안경비대 이동 중",
        "海岸警卫队正在前往": "해안경비대 이동 중",
        "海岸警卫队正在抵达": "해안경비대 현장 접근 중",
        "海岸警卫队正在抵達": "해안경비대 현장 접근 중",
        "海岸警卫队正在抵达现场": "해안경비대 현장 접근 중",
        "海岸警卫队正在抵達現場": "해안경비대 현장 접근 중",
        "海岸警卫队正在到达现场": "해안경비대 현장 접근 중",
        "海岸警卫队正在到達現場": "해안경비대 현장 접근 중",
        "海岸警卫队正抵達現場": "해안경비대 현장 접근 중",
        "海岸警卫队已到达现场": "해안경비대 현장 도착",
        "海岸警卫队已到達現場": "해안경비대 현장 도착",
        "海岸警卫队已抵达现场": "해안경비대 현장 도착",
        "海岸警卫队已抵達現場": "해안경비대 현장 도착",
        "海岸警卫队已到场": "해안경비대 현장 도착",
        "海岸警卫队已到場": "해안경비대 현장 도착",
        "海岸警卫队目前正在加油": "해안경비대 급유 중",
        "海岸警卫队正在加油": "해안경비대 급유 중",
        "海岸警卫队正在降落加油": "해안경비대 착륙 후 급유 중",
        "海岸警卫队正在返回基地加油": "해안경비대 기지 복귀 후 급유 예정",
        "海岸警卫队正在返回基地": "해안경비대 기지 복귀 중",
        "海岸警卫队目前正在加油，暂时无法出动": "해안경비대 급유 중 · 출동 불가",
        "海岸警卫队目前正在加油，暫時無法出動": "해안경비대 급유 중 · 출동 불가",
        "海岸警卫队撤回": "해안경비대 철수 지시",
        "海岸警卫队正在撤回": "해안경비대 철수 중",
        "海岸警卫队已撤回": "해안경비대 철수 완료",
        "海岸警卫队已派遣": "해안경비대 출동 지시",
        "海岸警卫队正在部署": "해안경비대 배치 중",
        "海岸警卫队待命": "해안경비대 대기",
        "海岸警卫队暂时无法出动": "해안경비대 일시 출동 불가",
        "海岸警卫队暫時無法出動": "해안경비대 일시 출동 불가",
        "海岸警衛隊正在赶来": "해안경비대 이동 중",
        "海岸警衛隊正在趕來": "해안경비대 이동 중",
        "海岸警衛隊现正赶来": "해안경비대 이동 중",
        "海岸警衛隊現正趕來": "해안경비대 이동 중",
        "海岸警衛隊正在前往": "해안경비대 이동 중",
        "海岸警衛隊正在抵达": "해안경비대 현장 접근 중",
        "海岸警衛隊正在抵達": "해안경비대 현장 접근 중",
        "海岸警衛隊正在抵达现场": "해안경비대 현장 접근 중",
        "海岸警衛隊正在抵達現場": "해안경비대 현장 접근 중",
        "海岸警衛隊正在到达现场": "해안경비대 현장 접근 중",
        "海岸警衛隊正在到達現場": "해안경비대 현장 접근 중",
        "海岸警衛隊正抵达现场": "해안경비대 현장 접근 중",
        "海岸警衛隊正抵達現場": "해안경비대 현장 접근 중",
        "海岸警衛隊已到达现场": "해안경비대 현장 도착",
        "海岸警衛隊已到達現場": "해안경비대 현장 도착",
        "海岸警衛隊已抵达现场": "해안경비대 현장 도착",
        "海岸警衛隊已抵達現場": "해안경비대 현장 도착",
        "海岸警衛隊已到场": "해안경비대 현장 도착",
        "海岸警衛隊已到場": "해안경비대 현장 도착",
        "海岸警衛隊目前正在加油": "해안경비대 급유 중",
        "海岸警衛隊正在加油": "해안경비대 급유 중",
        "海岸警衛隊正在降落加油": "해안경비대 착륙 후 급유 중",
        "海岸警衛隊正在返回基地加油": "해안경비대 기지 복귀 후 급유 예정",
        "海岸警衛隊正在返回基地": "해안경비대 기지 복귀 중",
        "海岸警衛隊目前正在加油，暂时无法出动": "해안경비대 급유 중 · 출동 불가",
        "海岸警衛隊目前正在加油，暫時無法出動": "해안경비대 급유 중 · 출동 불가",
        "海岸警衛隊撤回": "해안경비대 철수 지시",
        "海岸警衛隊正在撤回": "해안경비대 철수 중",
        "海岸警衛隊已撤回": "해안경비대 철수 완료",
        "海岸警衛隊已派遣": "해안경비대 출동 지시",
        "海岸警衛隊正在部署": "해안경비대 배치 중",
        "海岸警衛隊待命": "해안경비대 대기",
        "海岸警衛隊暂时无法出动": "해안경비대 일시 출동 불가",
        "海岸警衛隊暫時無法出動": "해안경비대 일시 출동 불가",
        "海岸警卫队各单位正在赶来": "해안 경비대 이동 중",
        "海岸警卫队各单位正在趕來": "해안 경비대 이동 중",
        "海岸警卫队各单位现正赶来": "해안 경비대 이동 중",
        "海岸警卫队各单位現正趕來": "해안 경비대 이동 중",
        "海岸警卫队各单位正在前往": "해안 경비대 이동 중",
        "海岸警卫队各单位正在抵達": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正在抵達現場": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正在到达现场": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正在到達現場": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正抵达现场": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位正抵達現場": "해안 경비대 현장 접근 중",
        "海岸警卫队各单位已到达现场": "해안 경비대 현장 도착",
        "海岸警卫队各单位已到達現場": "해안 경비대 현장 도착",
        "海岸警卫队各单位已抵达现场": "해안 경비대 현장 도착",
        "海岸警卫队各单位已抵達現場": "해안 경비대 현장 도착",
        "海岸警卫队各单位已到场": "해안 경비대 현장 도착",
        "海岸警卫队各单位已到場": "해안 경비대 현장 도착",
        "海岸警卫队各单位目前正在加油": "해안 경비대 급유 중",
        "海岸警卫队各单位正在加油": "해안 경비대 급유 중",
        "海岸警卫队各单位正在降落加油": "해안 경비대 착륙 후 급유 중",
        "海岸警卫队各单位正在返回基地加油": "해안 경비대 기지 복귀 후 급유 예정",
        "海岸警卫队各单位正在返回基地": "해안 경비대 기지 복귀 중",
        "海岸警卫队各单位目前正在加油，暂时无法出动": "해안 경비대 급유 중 · 출동 불가",
        "海岸警卫队各单位目前正在加油，暫時無法出動": "해안 경비대 급유 중 · 출동 불가",
        "海岸警卫队各单位撤回": "해안 경비대 철수 지시",
        "海岸警卫队各单位正在撤回": "해안 경비대 철수 중",
        "海岸警卫队各单位已撤回": "해안 경비대 철수 완료",
        "海岸警卫队各单位已派遣": "해안 경비대 출동 지시",
        "海岸警卫队各单位正在部署": "해안 경비대 배치 중",
        "海岸警卫队各单位待命": "해안 경비대 대기",
        "海岸警卫队各单位暂时无法出动": "해안 경비대 일시 출동 불가",
        "海岸警卫队各单位暫時無法出動": "해안 경비대 일시 출동 불가",
        "国安局各单位正在赶来": "국가안보국 이동 중",
        "国安局各单位正在趕來": "국가안보국 이동 중",
        "国安局各单位现正赶来": "국가안보국 이동 중",
        "国安局各单位現正趕來": "국가안보국 이동 중",
        "国安局各单位正在前往": "국가안보국 이동 중",
        "国安局各单位正在抵達": "국가안보국 현장 접근 중",
        "国安局各单位正在抵達現場": "국가안보국 현장 접근 중",
        "国安局各单位正在到达现场": "국가안보국 현장 접근 중",
        "国安局各单位正在到達現場": "국가안보국 현장 접근 중",
        "国安局各单位正抵达现场": "국가안보국 현장 접근 중",
        "国安局各单位正抵達現場": "국가안보국 현장 접근 중",
        "国安局各单位已到达现场": "국가안보국 현장 도착",
        "国安局各单位已到達現場": "국가안보국 현장 도착",
        "国安局各单位已抵达现场": "국가안보국 현장 도착",
        "国安局各单位已抵達現場": "국가안보국 현장 도착",
        "国安局各单位已到场": "국가안보국 현장 도착",
        "国安局各单位已到場": "국가안보국 현장 도착",
        "国安局各单位目前正在加油": "국가안보국 급유 중",
        "国安局各单位正在加油": "국가안보국 급유 중",
        "国安局各单位正在降落加油": "국가안보국 착륙 후 급유 중",
        "国安局各单位正在返回基地加油": "국가안보국 기지 복귀 후 급유 예정",
        "国安局各单位正在返回基地": "국가안보국 기지 복귀 중",
        "国安局各单位目前正在加油，暂时无法出动": "국가안보국 급유 중 · 출동 불가",
        "国安局各单位目前正在加油，暫時無法出動": "국가안보국 급유 중 · 출동 불가",
        "国安局各单位撤回": "국가안보국 철수 지시",
        "国安局各单位正在撤回": "국가안보국 철수 중",
        "国安局各单位已撤回": "국가안보국 철수 완료",
        "国安局各单位已派遣": "국가안보국 출동 지시",
        "国安局各单位正在部署": "국가안보국 배치 중",
        "国安局各单位待命": "국가안보국 대기",
        "国安局各单位暂时无法出动": "국가안보국 일시 출동 불가",
        "国安局各单位暫時無法出動": "국가안보국 일시 출동 불가",
        "更多警力正在赶来": "추가 병력 이동 중",
        "更多警力正在趕來": "추가 병력 이동 중",
        "更多警力现正赶来": "추가 병력 이동 중",
        "更多警力現正趕來": "추가 병력 이동 중",
        "更多警力正在前往": "추가 병력 이동 중",
        "更多警力正在抵达": "추가 병력 현장 접근 중",
        "更多警力正在抵達": "추가 병력 현장 접근 중",
        "更多警力正在抵達現場": "추가 병력 현장 접근 중",
        "更多警力正在到达现场": "추가 병력 현장 접근 중",
        "更多警力正在到達現場": "추가 병력 현장 접근 중",
        "更多警力正抵達現場": "추가 병력 현장 접근 중",
        "更多警力已到达现场": "추가 병력 현장 도착",
        "更多警力已到達現場": "추가 병력 현장 도착",
        "更多警力已抵达现场": "추가 병력 현장 도착",
        "更多警力已抵達現場": "추가 병력 현장 도착",
        "更多警力已到场": "추가 병력 현장 도착",
        "更多警力已到場": "추가 병력 현장 도착",
        "更多警力目前正在加油": "추가 병력 급유 중",
        "更多警力正在加油": "추가 병력 급유 중",
        "更多警力正在降落加油": "추가 병력 착륙 후 급유 중",
        "更多警力正在返回基地加油": "추가 병력 기지 복귀 후 급유 예정",
        "更多警力正在返回基地": "추가 병력 기지 복귀 중",
        "更多警力目前正在加油，暂时无法出动": "추가 병력 급유 중 · 출동 불가",
        "更多警力目前正在加油，暫時無法出動": "추가 병력 급유 중 · 출동 불가",
        "更多警力撤回": "추가 병력 철수 지시",
        "更多警力正在撤回": "추가 병력 철수 중",
        "更多警力已撤回": "추가 병력 철수 완료",
        "更多警力已派遣": "추가 병력 출동 지시",
        "更多警力正在部署": "추가 병력 배치 중",
        "更多警力待命": "추가 병력 대기",
        "更多警力暂时无法出动": "추가 병력 일시 출동 불가",
        "更多警力暫時無法出動": "추가 병력 일시 출동 불가",
        "额外警力正在赶来": "추가 병력 이동 중",
        "额外警力正在趕來": "추가 병력 이동 중",
        "额外警力现正赶来": "추가 병력 이동 중",
        "额外警力現正趕來": "추가 병력 이동 중",
        "额外警力正在前往": "추가 병력 이동 중",
        "额外警力正在抵达": "추가 병력 현장 접근 중",
        "额外警力正在抵達": "추가 병력 현장 접근 중",
        "额外警力正在抵达现场": "추가 병력 현장 접근 중",
        "额外警力正在抵達現場": "추가 병력 현장 접근 중",
        "额外警力正在到达现场": "추가 병력 현장 접근 중",
        "额外警力正在到達現場": "추가 병력 현장 접근 중",
        "额外警力正抵达现场": "추가 병력 현장 접근 중",
        "额外警力正抵達現場": "추가 병력 현장 접근 중",
        "额外警力已到达现场": "추가 병력 현장 도착",
        "额外警力已到達現場": "추가 병력 현장 도착",
        "额外警力已抵达现场": "추가 병력 현장 도착",
        "额外警力已抵達現場": "추가 병력 현장 도착",
        "额外警力已到场": "추가 병력 현장 도착",
        "额外警力已到場": "추가 병력 현장 도착",
        "额外警力目前正在加油": "추가 병력 급유 중",
        "额外警力正在加油": "추가 병력 급유 중",
        "额外警力正在降落加油": "추가 병력 착륙 후 급유 중",
        "额外警力正在返回基地加油": "추가 병력 기지 복귀 후 급유 예정",
        "额外警力正在返回基地": "추가 병력 기지 복귀 중",
        "额外警力目前正在加油，暂时无法出动": "추가 병력 급유 중 · 출동 불가",
        "额外警力目前正在加油，暫時無法出動": "추가 병력 급유 중 · 출동 불가",
        "额外警力撤回": "추가 병력 철수 지시",
        "额外警力正在撤回": "추가 병력 철수 중",
        "额外警力已撤回": "추가 병력 철수 완료",
        "额外警力已派遣": "추가 병력 출동 지시",
        "额外警力正在部署": "추가 병력 배치 중",
        "额外警力待命": "추가 병력 대기",
        "额外警力暂时无法出动": "추가 병력 일시 출동 불가",
        "额外警力暫時無法出動": "추가 병력 일시 출동 불가",
        "地面支援正在赶来": "지상 지원 이동 중",
        "地面支援正在趕來": "지상 지원 이동 중",
        "地面支援现正赶来": "지상 지원 이동 중",
        "地面支援現正趕來": "지상 지원 이동 중",
        "地面支援正在前往": "지상 지원 이동 중",
        "地面支援正在抵达": "지상 지원 현장 접근 중",
        "地面支援正在抵達": "지상 지원 현장 접근 중",
        "地面支援正在抵达现场": "지상 지원 현장 접근 중",
        "地面支援正在抵達現場": "지상 지원 현장 접근 중",
        "地面支援正在到达现场": "지상 지원 현장 접근 중",
        "地面支援正在到達現場": "지상 지원 현장 접근 중",
        "地面支援正抵达现场": "지상 지원 현장 접근 중",
        "地面支援正抵達現場": "지상 지원 현장 접근 중",
        "地面支援已到达现场": "지상 지원 현장 도착",
        "地面支援已到達現場": "지상 지원 현장 도착",
        "地面支援已抵达现场": "지상 지원 현장 도착",
        "地面支援已抵達現場": "지상 지원 현장 도착",
        "地面支援已到场": "지상 지원 현장 도착",
        "地面支援已到場": "지상 지원 현장 도착",
        "地面支援目前正在加油": "지상 지원 급유 중",
        "地面支援正在加油": "지상 지원 급유 중",
        "地面支援正在降落加油": "지상 지원 착륙 후 급유 중",
        "地面支援正在返回基地加油": "지상 지원 기지 복귀 후 급유 예정",
        "地面支援正在返回基地": "지상 지원 기지 복귀 중",
        "地面支援目前正在加油，暂时无法出动": "지상 지원 급유 중 · 출동 불가",
        "地面支援目前正在加油，暫時無法出動": "지상 지원 급유 중 · 출동 불가",
        "地面支援撤回": "지상 지원 철수 지시",
        "地面支援正在撤回": "지상 지원 철수 중",
        "地面支援已撤回": "지상 지원 철수 완료",
        "地面支援已派遣": "지상 지원 출동 지시",
        "地面支援正在部署": "지상 지원 배치 중",
        "地面支援待命": "지상 지원 대기",
        "地面支援暂时无法出动": "지상 지원 일시 출동 불가",
        "地面支援暫時無法出動": "지상 지원 일시 출동 불가",
        "巡逻单位正在赶来": "순찰 병력 이동 중",
        "巡逻单位正在趕來": "순찰 병력 이동 중",
        "巡逻单位现正赶来": "순찰 병력 이동 중",
        "巡逻单位現正趕來": "순찰 병력 이동 중",
        "巡逻单位正在前往": "순찰 병력 이동 중",
        "巡逻单位正在抵达": "순찰 병력 현장 접근 중",
        "巡逻单位正在抵達": "순찰 병력 현장 접근 중",
        "巡逻单位正在抵达现场": "순찰 병력 현장 접근 중",
        "巡逻单位正在抵達現場": "순찰 병력 현장 접근 중",
        "巡逻单位正在到达现场": "순찰 병력 현장 접근 중",
        "巡逻单位正在到達現場": "순찰 병력 현장 접근 중",
        "巡逻单位正抵达现场": "순찰 병력 현장 접근 중",
        "巡逻单位正抵達現場": "순찰 병력 현장 접근 중",
        "巡逻单位已到达现场": "순찰 병력 현장 도착",
        "巡逻单位已到達現場": "순찰 병력 현장 도착",
        "巡逻单位已抵达现场": "순찰 병력 현장 도착",
        "巡逻单位已抵達現場": "순찰 병력 현장 도착",
        "巡逻单位已到场": "순찰 병력 현장 도착",
        "巡逻单位已到場": "순찰 병력 현장 도착",
        "巡逻单位目前正在加油": "순찰 병력 급유 중",
        "巡逻单位正在加油": "순찰 병력 급유 중",
        "巡逻单位正在降落加油": "순찰 병력 착륙 후 급유 중",
        "巡逻单位正在返回基地加油": "순찰 병력 기지 복귀 후 급유 예정",
        "巡逻单位正在返回基地": "순찰 병력 기지 복귀 중",
        "巡逻单位目前正在加油，暂时无法出动": "순찰 병력 급유 중 · 출동 불가",
        "巡逻单位目前正在加油，暫時無法出動": "순찰 병력 급유 중 · 출동 불가",
        "巡逻单位撤回": "순찰 병력 철수 지시",
        "巡逻单位正在撤回": "순찰 병력 철수 중",
        "巡逻单位已撤回": "순찰 병력 철수 완료",
        "巡逻单位已派遣": "순찰 병력 출동 지시",
        "巡逻单位正在部署": "순찰 병력 배치 중",
        "巡逻单位待命": "순찰 병력 대기",
        "巡逻单位暂时无法出动": "순찰 병력 일시 출동 불가",
        "巡逻单位暫時無法出動": "순찰 병력 일시 출동 불가",
        "巡邏單位正在赶来": "순찰 병력 이동 중",
        "巡邏單位正在趕來": "순찰 병력 이동 중",
        "巡邏單位现正赶来": "순찰 병력 이동 중",
        "巡邏單位現正趕來": "순찰 병력 이동 중",
        "巡邏單位正在前往": "순찰 병력 이동 중",
        "巡邏單位正在抵达": "순찰 병력 현장 접근 중",
        "巡邏單位正在抵達": "순찰 병력 현장 접근 중",
        "巡邏單位正在抵达现场": "순찰 병력 현장 접근 중",
        "巡邏單位正在抵達現場": "순찰 병력 현장 접근 중",
        "巡邏單位正在到达现场": "순찰 병력 현장 접근 중",
        "巡邏單位正在到達現場": "순찰 병력 현장 접근 중",
        "巡邏單位正抵达现场": "순찰 병력 현장 접근 중",
        "巡邏單位正抵達現場": "순찰 병력 현장 접근 중",
        "巡邏單位已到达现场": "순찰 병력 현장 도착",
        "巡邏單位已到達現場": "순찰 병력 현장 도착",
        "巡邏單位已抵达现场": "순찰 병력 현장 도착",
        "巡邏單位已抵達現場": "순찰 병력 현장 도착",
        "巡邏單位已到场": "순찰 병력 현장 도착",
        "巡邏單位已到場": "순찰 병력 현장 도착",
        "巡邏單位目前正在加油": "순찰 병력 급유 중",
        "巡邏單位正在加油": "순찰 병력 급유 중",
        "巡邏單位正在降落加油": "순찰 병력 착륙 후 급유 중",
        "巡邏單位正在返回基地加油": "순찰 병력 기지 복귀 후 급유 예정",
        "巡邏單位正在返回基地": "순찰 병력 기지 복귀 중",
        "巡邏單位目前正在加油，暂时无法出动": "순찰 병력 급유 중 · 출동 불가",
        "巡邏單位目前正在加油，暫時無法出動": "순찰 병력 급유 중 · 출동 불가",
        "巡邏單位撤回": "순찰 병력 철수 지시",
        "巡邏單位正在撤回": "순찰 병력 철수 중",
        "巡邏單位已撤回": "순찰 병력 철수 완료",
        "巡邏單位已派遣": "순찰 병력 출동 지시",
        "巡邏單位正在部署": "순찰 병력 배치 중",
        "巡邏單位待命": "순찰 병력 대기",
        "巡邏單位暂时无法出动": "순찰 병력 일시 출동 불가",
        "巡邏單位暫時無法出動": "순찰 병력 일시 출동 불가",
        "air support en route": "공중 지원 이동 중",
        "air support arriving on scene": "공중 지원 현장 접근 중",
        "air support on scene": "공중 지원 현장 도착",
        "air support refueling": "공중 지원 급유 중",
        "air support returning to base": "공중 지원 기지 복귀 중",
        "air support unavailable": "공중 지원 지원 불가",
        "air unit en route": "공중 지원 이동 중",
        "air unit arriving on scene": "공중 지원 현장 접근 중",
        "air unit on scene": "공중 지원 현장 도착",
        "air unit refueling": "공중 지원 급유 중",
        "air unit returning to base": "공중 지원 기지 복귀 중",
        "air unit unavailable": "공중 지원 지원 불가",
        "air one en route": "항공 1호 이동 중",
        "air one arriving on scene": "항공 1호 현장 접근 중",
        "air one on scene": "항공 1호 현장 도착",
        "air one refueling": "항공 1호 급유 중",
        "air one returning to base": "항공 1호 기지 복귀 중",
        "air one unavailable": "항공 1호 지원 불가",
        "air two en route": "항공 2호 이동 중",
        "air two arriving on scene": "항공 2호 현장 접근 중",
        "air two on scene": "항공 2호 현장 도착",
        "air two refueling": "항공 2호 급유 중",
        "air two returning to base": "항공 2호 기지 복귀 중",
        "air two unavailable": "항공 2호 지원 불가",
        "swat en route": "SWAT 이동 중",
        "swat arriving on scene": "SWAT 현장 접근 중",
        "swat on scene": "SWAT 현장 도착",
        "swat refueling": "SWAT 급유 중",
        "swat returning to base": "SWAT 기지 복귀 중",
        "swat unavailable": "SWAT 지원 불가",
        "swat unit en route": "SWAT 이동 중",
        "swat unit arriving on scene": "SWAT 현장 접근 중",
        "swat unit on scene": "SWAT 현장 도착",
        "swat unit refueling": "SWAT 급유 중",
        "swat unit returning to base": "SWAT 기지 복귀 중",
        "swat unit unavailable": "SWAT 지원 불가",
        "tactical unit en route": "전술 병력 이동 중",
        "tactical unit arriving on scene": "전술 병력 현장 접근 중",
        "tactical unit on scene": "전술 병력 현장 도착",
        "tactical unit refueling": "전술 병력 급유 중",
        "tactical unit returning to base": "전술 병력 기지 복귀 중",
        "tactical unit unavailable": "전술 병력 지원 불가",
        "tactical support en route": "전술팀 이동 중",
        "tactical support arriving on scene": "전술팀 현장 접근 중",
        "tactical support on scene": "전술팀 현장 도착",
        "tactical support refueling": "전술팀 급유 중",
        "tactical support returning to base": "전술팀 기지 복귀 중",
        "tactical support unavailable": "전술팀 지원 불가",
        "backup en route": "지원 병력 이동 중",
        "backup arriving on scene": "지원 병력 현장 접근 중",
        "backup on scene": "지원 병력 현장 도착",
        "backup refueling": "지원 병력 급유 중",
        "backup returning to base": "지원 병력 기지 복귀 중",
        "backup unavailable": "지원 병력 지원 불가",
        "support en route": "지원 병력 이동 중",
        "support arriving on scene": "지원 병력 현장 접근 중",
        "support on scene": "지원 병력 현장 도착",
        "support refueling": "지원 병력 급유 중",
        "support returning to base": "지원 병력 기지 복귀 중",
        "support unavailable": "지원 병력 지원 불가",
        "police unit en route": "경찰 병력 이동 중",
        "police unit arriving on scene": "경찰 병력 현장 접근 중",
        "police unit on scene": "경찰 병력 현장 도착",
        "police unit refueling": "경찰 병력 급유 중",
        "police unit returning to base": "경찰 병력 기지 복귀 중",
        "police unit unavailable": "경찰 병력 지원 불가",
        "patrol unit en route": "순찰 병력 이동 중",
        "patrol unit arriving on scene": "순찰 병력 현장 접근 중",
        "patrol unit on scene": "순찰 병력 현장 도착",
        "patrol unit refueling": "순찰 병력 급유 중",
        "patrol unit returning to base": "순찰 병력 기지 복귀 중",
        "patrol unit unavailable": "순찰 병력 지원 불가",
        "k9 unit en route": "K9 경찰견 부대 이동 중",
        "k9 unit arriving on scene": "K9 경찰견 부대 현장 접근 중",
        "k9 unit on scene": "K9 경찰견 부대 현장 도착",
        "k9 unit refueling": "K9 경찰견 부대 급유 중",
        "k9 unit returning to base": "K9 경찰견 부대 기지 복귀 중",
        "k9 unit unavailable": "K9 경찰견 부대 지원 불가",
        "军方支援正在赶来": "군 지원 이동 중",
        "军方支援正在趕來": "군 지원 이동 중",
        "军方支援现正赶来": "군 지원 이동 중",
        "军方支援現正趕來": "군 지원 이동 중",
        "军方支援正在前往": "군 지원 이동 중",
        "军方支援正在抵达": "군 지원 현장 접근 중",
        "军方支援正在抵達": "군 지원 현장 접근 중",
        "军方支援正在抵达现场": "군 지원 현장 접근 중",
        "军方支援正在抵達現場": "군 지원 현장 접근 중",
        "军方支援正在到达现场": "군 지원 현장 접근 중",
        "军方支援正在到達現場": "군 지원 현장 접근 중",
        "军方支援正抵达现场": "군 지원 현장 접근 중",
        "军方支援正抵達現場": "군 지원 현장 접근 중",
        "军方支援已到达现场": "군 지원 현장 도착",
        "军方支援已到達現場": "군 지원 현장 도착",
        "军方支援已抵达现场": "군 지원 현장 도착",
        "军方支援已抵達現場": "군 지원 현장 도착",
        "军方支援已到场": "군 지원 현장 도착",
        "军方支援已到場": "군 지원 현장 도착",
        "军方支援目前正在加油": "군 지원 급유 중",
        "军方支援正在加油": "군 지원 급유 중",
        "军方支援正在降落加油": "군 지원 착륙 후 급유 중",
        "军方支援正在返回基地加油": "군 지원 기지 복귀 후 급유 예정",
        "军方支援正在返回基地": "군 지원 기지 복귀 중",
        "军方支援目前正在加油，暂时无法出动": "군 지원 급유 중 · 출동 불가",
        "军方支援目前正在加油，暫時無法出動": "군 지원 급유 중 · 출동 불가",
        "军方支援撤回": "군 지원 철수 지시",
        "军方支援正在撤回": "군 지원 철수 중",
        "军方支援已撤回": "군 지원 철수 완료",
        "军方支援已派遣": "군 지원 출동 지시",
        "军方支援正在部署": "군 지원 배치 중",
        "军方支援待命": "군 지원 대기",
        "军方支援暂时无法出动": "군 지원 일시 출동 불가",
        "军方支援暫時無法出動": "군 지원 일시 출동 불가",
        "軍方支援正在赶来": "군 지원 이동 중",
        "軍方支援正在趕來": "군 지원 이동 중",
        "軍方支援现正赶来": "군 지원 이동 중",
        "軍方支援現正趕來": "군 지원 이동 중",
        "軍方支援正在前往": "군 지원 이동 중",
        "軍方支援正在抵达": "군 지원 현장 접근 중",
        "軍方支援正在抵達": "군 지원 현장 접근 중",
        "軍方支援正在抵达现场": "군 지원 현장 접근 중",
        "軍方支援正在抵達現場": "군 지원 현장 접근 중",
        "軍方支援正在到达现场": "군 지원 현장 접근 중",
        "軍方支援正在到達現場": "군 지원 현장 접근 중",
        "軍方支援正抵达现场": "군 지원 현장 접근 중",
        "軍方支援正抵達現場": "군 지원 현장 접근 중",
        "軍方支援已到达现场": "군 지원 현장 도착",
        "軍方支援已到達現場": "군 지원 현장 도착",
        "軍方支援已抵达现场": "군 지원 현장 도착",
        "軍方支援已抵達現場": "군 지원 현장 도착",
        "軍方支援已到场": "군 지원 현장 도착",
        "軍方支援已到場": "군 지원 현장 도착",
        "軍方支援目前正在加油": "군 지원 급유 중",
        "軍方支援正在加油": "군 지원 급유 중",
        "軍方支援正在降落加油": "군 지원 착륙 후 급유 중",
        "軍方支援正在返回基地加油": "군 지원 기지 복귀 후 급유 예정",
        "軍方支援正在返回基地": "군 지원 기지 복귀 중",
        "軍方支援目前正在加油，暂时无法出动": "군 지원 급유 중 · 출동 불가",
        "軍方支援目前正在加油，暫時無法出動": "군 지원 급유 중 · 출동 불가",
        "軍方支援撤回": "군 지원 철수 지시",
        "軍方支援正在撤回": "군 지원 철수 중",
        "軍方支援已撤回": "군 지원 철수 완료",
        "軍方支援已派遣": "군 지원 출동 지시",
        "軍方支援正在部署": "군 지원 배치 중",
        "軍方支援待命": "군 지원 대기",
        "軍方支援暂时无法出动": "군 지원 일시 출동 불가",
        "軍方支援暫時無法出動": "군 지원 일시 출동 불가",
        "军方增援正在赶来": "군 증원 병력 이동 중",
        "军方增援正在趕來": "군 증원 병력 이동 중",
        "军方增援现正赶来": "군 증원 병력 이동 중",
        "军方增援現正趕來": "군 증원 병력 이동 중",
        "军方增援正在前往": "군 증원 병력 이동 중",
        "军方增援正在抵达": "군 증원 병력 현장 접근 중",
        "军方增援正在抵達": "군 증원 병력 현장 접근 중",
        "军方增援正在抵达现场": "군 증원 병력 현장 접근 중",
        "军方增援正在抵達現場": "군 증원 병력 현장 접근 중",
        "军方增援正在到达现场": "군 증원 병력 현장 접근 중",
        "军方增援正在到達現場": "군 증원 병력 현장 접근 중",
        "军方增援正抵达现场": "군 증원 병력 현장 접근 중",
        "军方增援正抵達現場": "군 증원 병력 현장 접근 중",
        "军方增援已到达现场": "군 증원 병력 현장 도착",
        "军方增援已到達現場": "군 증원 병력 현장 도착",
        "军方增援已抵达现场": "군 증원 병력 현장 도착",
        "军方增援已抵達現場": "군 증원 병력 현장 도착",
        "军方增援已到场": "군 증원 병력 현장 도착",
        "军方增援已到場": "군 증원 병력 현장 도착",
        "军方增援目前正在加油": "군 증원 병력 급유 중",
        "军方增援正在加油": "군 증원 병력 급유 중",
        "军方增援正在降落加油": "군 증원 병력 착륙 후 급유 중",
        "军方增援正在返回基地加油": "군 증원 병력 기지 복귀 후 급유 예정",
        "军方增援正在返回基地": "군 증원 병력 기지 복귀 중",
        "军方增援目前正在加油，暂时无法出动": "군 증원 병력 급유 중 · 출동 불가",
        "军方增援目前正在加油，暫時無法出動": "군 증원 병력 급유 중 · 출동 불가",
        "军方增援撤回": "군 증원 병력 철수 지시",
        "军方增援正在撤回": "군 증원 병력 철수 중",
        "军方增援已撤回": "군 증원 병력 철수 완료",
        "军方增援已派遣": "군 증원 병력 출동 지시",
        "军方增援正在部署": "군 증원 병력 배치 중",
        "军方增援待命": "군 증원 병력 대기",
        "军方增援暂时无法出动": "군 증원 병력 일시 출동 불가",
        "军方增援暫時無法出動": "군 증원 병력 일시 출동 불가",
        "軍方增援正在赶来": "군 증원 병력 이동 중",
        "軍方增援正在趕來": "군 증원 병력 이동 중",
        "軍方增援现正赶来": "군 증원 병력 이동 중",
        "軍方增援現正趕來": "군 증원 병력 이동 중",
        "軍方增援正在前往": "군 증원 병력 이동 중",
        "軍方增援正在抵达": "군 증원 병력 현장 접근 중",
        "軍方增援正在抵達": "군 증원 병력 현장 접근 중",
        "軍方增援正在抵达现场": "군 증원 병력 현장 접근 중",
        "軍方增援正在抵達現場": "군 증원 병력 현장 접근 중",
        "軍方增援正在到达现场": "군 증원 병력 현장 접근 중",
        "軍方增援正在到達現場": "군 증원 병력 현장 접근 중",
        "軍方增援正抵达现场": "군 증원 병력 현장 접근 중",
        "軍方增援正抵達現場": "군 증원 병력 현장 접근 중",
        "軍方增援已到达现场": "군 증원 병력 현장 도착",
        "軍方增援已到達現場": "군 증원 병력 현장 도착",
        "軍方增援已抵达现场": "군 증원 병력 현장 도착",
        "軍方增援已抵達現場": "군 증원 병력 현장 도착",
        "軍方增援已到场": "군 증원 병력 현장 도착",
        "軍方增援已到場": "군 증원 병력 현장 도착",
        "軍方增援目前正在加油": "군 증원 병력 급유 중",
        "軍方增援正在加油": "군 증원 병력 급유 중",
        "軍方增援正在降落加油": "군 증원 병력 착륙 후 급유 중",
        "軍方增援正在返回基地加油": "군 증원 병력 기지 복귀 후 급유 예정",
        "軍方增援正在返回基地": "군 증원 병력 기지 복귀 중",
        "軍方增援目前正在加油，暂时无法出动": "군 증원 병력 급유 중 · 출동 불가",
        "軍方增援目前正在加油，暫時無法出動": "군 증원 병력 급유 중 · 출동 불가",
        "軍方增援撤回": "군 증원 병력 철수 지시",
        "軍方增援正在撤回": "군 증원 병력 철수 중",
        "軍方增援已撤回": "군 증원 병력 철수 완료",
        "軍方增援已派遣": "군 증원 병력 출동 지시",
        "軍方增援正在部署": "군 증원 병력 배치 중",
        "軍方增援待命": "군 증원 병력 대기",
        "軍方增援暂时无法出动": "군 증원 병력 일시 출동 불가",
        "軍方增援暫時無法出動": "군 증원 병력 일시 출동 불가",
        "军事支援正在赶来": "군 지원 이동 중",
        "军事支援正在趕來": "군 지원 이동 중",
        "军事支援现正赶来": "군 지원 이동 중",
        "军事支援現正趕來": "군 지원 이동 중",
        "军事支援正在前往": "군 지원 이동 중",
        "军事支援正在抵达": "군 지원 현장 접근 중",
        "军事支援正在抵達": "군 지원 현장 접근 중",
        "军事支援正在抵达现场": "군 지원 현장 접근 중",
        "军事支援正在抵達現場": "군 지원 현장 접근 중",
        "军事支援正在到达现场": "군 지원 현장 접근 중",
        "军事支援正在到達現場": "군 지원 현장 접근 중",
        "军事支援正抵达现场": "군 지원 현장 접근 중",
        "军事支援正抵達現場": "군 지원 현장 접근 중",
        "军事支援已到达现场": "군 지원 현장 도착",
        "军事支援已到達現場": "군 지원 현장 도착",
        "军事支援已抵达现场": "군 지원 현장 도착",
        "军事支援已抵達現場": "군 지원 현장 도착",
        "军事支援已到场": "군 지원 현장 도착",
        "军事支援已到場": "군 지원 현장 도착",
        "军事支援目前正在加油": "군 지원 급유 중",
        "军事支援正在加油": "군 지원 급유 중",
        "军事支援正在降落加油": "군 지원 착륙 후 급유 중",
        "军事支援正在返回基地加油": "군 지원 기지 복귀 후 급유 예정",
        "军事支援正在返回基地": "군 지원 기지 복귀 중",
        "军事支援目前正在加油，暂时无法出动": "군 지원 급유 중 · 출동 불가",
        "军事支援目前正在加油，暫時無法出動": "군 지원 급유 중 · 출동 불가",
        "军事支援撤回": "군 지원 철수 지시",
        "军事支援正在撤回": "군 지원 철수 중",
        "军事支援已撤回": "군 지원 철수 완료",
        "军事支援已派遣": "군 지원 출동 지시",
        "军事支援正在部署": "군 지원 배치 중",
        "军事支援待命": "군 지원 대기",
        "军事支援暂时无法出动": "군 지원 일시 출동 불가",
        "军事支援暫時無法出動": "군 지원 일시 출동 불가",
        "軍事支援正在赶来": "군 지원 이동 중",
        "軍事支援正在趕來": "군 지원 이동 중",
        "軍事支援现正赶来": "군 지원 이동 중",
        "軍事支援現正趕來": "군 지원 이동 중",
        "軍事支援正在前往": "군 지원 이동 중",
        "軍事支援正在抵达": "군 지원 현장 접근 중",
        "軍事支援正在抵達": "군 지원 현장 접근 중",
        "軍事支援正在抵达现场": "군 지원 현장 접근 중",
        "軍事支援正在抵達現場": "군 지원 현장 접근 중",
        "軍事支援正在到达现场": "군 지원 현장 접근 중",
        "軍事支援正在到達現場": "군 지원 현장 접근 중",
        "軍事支援正抵达现场": "군 지원 현장 접근 중",
        "軍事支援正抵達現場": "군 지원 현장 접근 중",
        "軍事支援已到达现场": "군 지원 현장 도착",
        "軍事支援已到達現場": "군 지원 현장 도착",
        "軍事支援已抵达现场": "군 지원 현장 도착",
        "軍事支援已抵達現場": "군 지원 현장 도착",
        "軍事支援已到场": "군 지원 현장 도착",
        "軍事支援已到場": "군 지원 현장 도착",
        "軍事支援目前正在加油": "군 지원 급유 중",
        "軍事支援正在加油": "군 지원 급유 중",
        "軍事支援正在降落加油": "군 지원 착륙 후 급유 중",
        "軍事支援正在返回基地加油": "군 지원 기지 복귀 후 급유 예정",
        "軍事支援正在返回基地": "군 지원 기지 복귀 중",
        "軍事支援目前正在加油，暂时无法出动": "군 지원 급유 중 · 출동 불가",
        "軍事支援目前正在加油，暫時無法出動": "군 지원 급유 중 · 출동 불가",
        "軍事支援撤回": "군 지원 철수 지시",
        "軍事支援正在撤回": "군 지원 철수 중",
        "軍事支援已撤回": "군 지원 철수 완료",
        "軍事支援已派遣": "군 지원 출동 지시",
        "軍事支援正在部署": "군 지원 배치 중",
        "軍事支援待命": "군 지원 대기",
        "軍事支援暂时无法出动": "군 지원 일시 출동 불가",
        "軍事支援暫時無法出動": "군 지원 일시 출동 불가",
        "狙击手支援正在赶来": "저격수 지원 이동 중",
        "狙击手支援正在趕來": "저격수 지원 이동 중",
        "狙击手支援现正赶来": "저격수 지원 이동 중",
        "狙击手支援現正趕來": "저격수 지원 이동 중",
        "狙击手支援正在前往": "저격수 지원 이동 중",
        "狙击手支援正在抵达": "저격수 지원 현장 접근 중",
        "狙击手支援正在抵達": "저격수 지원 현장 접근 중",
        "狙击手支援正在抵达现场": "저격수 지원 현장 접근 중",
        "狙击手支援正在抵達現場": "저격수 지원 현장 접근 중",
        "狙击手支援正在到达现场": "저격수 지원 현장 접근 중",
        "狙击手支援正在到達現場": "저격수 지원 현장 접근 중",
        "狙击手支援正抵达现场": "저격수 지원 현장 접근 중",
        "狙击手支援正抵達現場": "저격수 지원 현장 접근 중",
        "狙击手支援已到达现场": "저격수 지원 현장 도착",
        "狙击手支援已到達現場": "저격수 지원 현장 도착",
        "狙击手支援已抵达现场": "저격수 지원 현장 도착",
        "狙击手支援已抵達現場": "저격수 지원 현장 도착",
        "狙击手支援已到场": "저격수 지원 현장 도착",
        "狙击手支援已到場": "저격수 지원 현장 도착",
        "狙击手支援目前正在加油": "저격수 지원 급유 중",
        "狙击手支援正在加油": "저격수 지원 급유 중",
        "狙击手支援正在降落加油": "저격수 지원 착륙 후 급유 중",
        "狙击手支援正在返回基地加油": "저격수 지원 기지 복귀 후 급유 예정",
        "狙击手支援正在返回基地": "저격수 지원 기지 복귀 중",
        "狙击手支援目前正在加油，暂时无法出动": "저격수 지원 급유 중 · 출동 불가",
        "狙击手支援目前正在加油，暫時無法出動": "저격수 지원 급유 중 · 출동 불가",
        "狙击手支援撤回": "저격수 지원 철수 지시",
        "狙击手支援正在撤回": "저격수 지원 철수 중",
        "狙击手支援已撤回": "저격수 지원 철수 완료",
        "狙击手支援已派遣": "저격수 지원 출동 지시",
        "狙击手支援正在部署": "저격수 지원 배치 중",
        "狙击手支援待命": "저격수 지원 대기",
        "狙击手支援暂时无法出动": "저격수 지원 일시 출동 불가",
        "狙击手支援暫時無法出動": "저격수 지원 일시 출동 불가",
        "狙擊手支援正在赶来": "저격수 지원 이동 중",
        "狙擊手支援正在趕來": "저격수 지원 이동 중",
        "狙擊手支援现正赶来": "저격수 지원 이동 중",
        "狙擊手支援現正趕來": "저격수 지원 이동 중",
        "狙擊手支援正在前往": "저격수 지원 이동 중",
        "狙擊手支援正在抵达": "저격수 지원 현장 접근 중",
        "狙擊手支援正在抵達": "저격수 지원 현장 접근 중",
        "狙擊手支援正在抵达现场": "저격수 지원 현장 접근 중",
        "狙擊手支援正在抵達現場": "저격수 지원 현장 접근 중",
        "狙擊手支援正在到达现场": "저격수 지원 현장 접근 중",
        "狙擊手支援正在到達現場": "저격수 지원 현장 접근 중",
        "狙擊手支援正抵达现场": "저격수 지원 현장 접근 중",
        "狙擊手支援正抵達現場": "저격수 지원 현장 접근 중",
        "狙擊手支援已到达现场": "저격수 지원 현장 도착",
        "狙擊手支援已到達現場": "저격수 지원 현장 도착",
        "狙擊手支援已抵达现场": "저격수 지원 현장 도착",
        "狙擊手支援已抵達現場": "저격수 지원 현장 도착",
        "狙擊手支援已到场": "저격수 지원 현장 도착",
        "狙擊手支援已到場": "저격수 지원 현장 도착",
        "狙擊手支援目前正在加油": "저격수 지원 급유 중",
        "狙擊手支援正在加油": "저격수 지원 급유 중",
        "狙擊手支援正在降落加油": "저격수 지원 착륙 후 급유 중",
        "狙擊手支援正在返回基地加油": "저격수 지원 기지 복귀 후 급유 예정",
        "狙擊手支援正在返回基地": "저격수 지원 기지 복귀 중",
        "狙擊手支援目前正在加油，暂时无法出动": "저격수 지원 급유 중 · 출동 불가",
        "狙擊手支援目前正在加油，暫時無法出動": "저격수 지원 급유 중 · 출동 불가",
        "狙擊手支援撤回": "저격수 지원 철수 지시",
        "狙擊手支援正在撤回": "저격수 지원 철수 중",
        "狙擊手支援已撤回": "저격수 지원 철수 완료",
        "狙擊手支援已派遣": "저격수 지원 출동 지시",
        "狙擊手支援正在部署": "저격수 지원 배치 중",
        "狙擊手支援待命": "저격수 지원 대기",
        "狙擊手支援暂时无法出动": "저격수 지원 일시 출동 불가",
        "狙擊手支援暫時無法出動": "저격수 지원 일시 출동 불가",
        "狙击手正在赶来": "저격수 이동 중",
        "狙击手正在趕來": "저격수 이동 중",
        "狙击手现正赶来": "저격수 이동 중",
        "狙击手現正趕來": "저격수 이동 중",
        "狙击手正在前往": "저격수 이동 중",
        "狙击手正在抵达": "저격수 현장 접근 중",
        "狙击手正在抵達": "저격수 현장 접근 중",
        "狙击手正在抵达现场": "저격수 현장 접근 중",
        "狙击手正在抵達現場": "저격수 현장 접근 중",
        "狙击手正在到达现场": "저격수 현장 접근 중",
        "狙击手正在到達現場": "저격수 현장 접근 중",
        "狙击手正抵达现场": "저격수 현장 접근 중",
        "狙击手正抵達現場": "저격수 현장 접근 중",
        "狙击手已到达现场": "저격수 현장 도착",
        "狙击手已到達現場": "저격수 현장 도착",
        "狙击手已抵达现场": "저격수 현장 도착",
        "狙击手已抵達現場": "저격수 현장 도착",
        "狙击手已到场": "저격수 현장 도착",
        "狙击手已到場": "저격수 현장 도착",
        "狙击手目前正在加油": "저격수 급유 중",
        "狙击手正在加油": "저격수 급유 중",
        "狙击手正在降落加油": "저격수 착륙 후 급유 중",
        "狙击手正在返回基地加油": "저격수 기지 복귀 후 급유 예정",
        "狙击手正在返回基地": "저격수 기지 복귀 중",
        "狙击手目前正在加油，暂时无法出动": "저격수 급유 중 · 출동 불가",
        "狙击手目前正在加油，暫時無法出動": "저격수 급유 중 · 출동 불가",
        "狙击手撤回": "저격수 철수 지시",
        "狙击手正在撤回": "저격수 철수 중",
        "狙击手已撤回": "저격수 철수 완료",
        "狙击手已派遣": "저격수 출동 지시",
        "狙击手正在部署": "저격수 배치 중",
        "狙击手待命": "저격수 대기",
        "狙击手暂时无法出动": "저격수 일시 출동 불가",
        "狙击手暫時無法出動": "저격수 일시 출동 불가",
        "狙擊手正在赶来": "저격수 이동 중",
        "狙擊手正在趕來": "저격수 이동 중",
        "狙擊手现正赶来": "저격수 이동 중",
        "狙擊手現正趕來": "저격수 이동 중",
        "狙擊手正在前往": "저격수 이동 중",
        "狙擊手正在抵达": "저격수 현장 접근 중",
        "狙擊手正在抵達": "저격수 현장 접근 중",
        "狙擊手正在抵达现场": "저격수 현장 접근 중",
        "狙擊手正在抵達現場": "저격수 현장 접근 중",
        "狙擊手正在到达现场": "저격수 현장 접근 중",
        "狙擊手正在到達現場": "저격수 현장 접근 중",
        "狙擊手正抵达现场": "저격수 현장 접근 중",
        "狙擊手正抵達現場": "저격수 현장 접근 중",
        "狙擊手已到达现场": "저격수 현장 도착",
        "狙擊手已到達現場": "저격수 현장 도착",
        "狙擊手已抵达现场": "저격수 현장 도착",
        "狙擊手已抵達現場": "저격수 현장 도착",
        "狙擊手已到场": "저격수 현장 도착",
        "狙擊手已到場": "저격수 현장 도착",
        "狙擊手目前正在加油": "저격수 급유 중",
        "狙擊手正在加油": "저격수 급유 중",
        "狙擊手正在降落加油": "저격수 착륙 후 급유 중",
        "狙擊手正在返回基地加油": "저격수 기지 복귀 후 급유 예정",
        "狙擊手正在返回基地": "저격수 기지 복귀 중",
        "狙擊手目前正在加油，暂时无法出动": "저격수 급유 중 · 출동 불가",
        "狙擊手目前正在加油，暫時無法出動": "저격수 급유 중 · 출동 불가",
        "狙擊手撤回": "저격수 철수 지시",
        "狙擊手正在撤回": "저격수 철수 중",
        "狙擊手已撤回": "저격수 철수 완료",
        "狙擊手已派遣": "저격수 출동 지시",
        "狙擊手正在部署": "저격수 배치 중",
        "狙擊手待命": "저격수 대기",
        "狙擊手暂时无法出动": "저격수 일시 출동 불가",
        "狙擊手暫時無法出動": "저격수 일시 출동 불가",
        "坦克支援正在赶来": "전차 지원 이동 중",
        "坦克支援正在趕來": "전차 지원 이동 중",
        "坦克支援现正赶来": "전차 지원 이동 중",
        "坦克支援現正趕來": "전차 지원 이동 중",
        "坦克支援正在前往": "전차 지원 이동 중",
        "坦克支援正在抵达": "전차 지원 현장 접근 중",
        "坦克支援正在抵達": "전차 지원 현장 접근 중",
        "坦克支援正在抵达现场": "전차 지원 현장 접근 중",
        "坦克支援正在抵達現場": "전차 지원 현장 접근 중",
        "坦克支援正在到达现场": "전차 지원 현장 접근 중",
        "坦克支援正在到達現場": "전차 지원 현장 접근 중",
        "坦克支援正抵达现场": "전차 지원 현장 접근 중",
        "坦克支援正抵達現場": "전차 지원 현장 접근 중",
        "坦克支援已到达现场": "전차 지원 현장 도착",
        "坦克支援已到達現場": "전차 지원 현장 도착",
        "坦克支援已抵达现场": "전차 지원 현장 도착",
        "坦克支援已抵達現場": "전차 지원 현장 도착",
        "坦克支援已到场": "전차 지원 현장 도착",
        "坦克支援已到場": "전차 지원 현장 도착",
        "坦克支援目前正在加油": "전차 지원 급유 중",
        "坦克支援正在加油": "전차 지원 급유 중",
        "坦克支援正在降落加油": "전차 지원 착륙 후 급유 중",
        "坦克支援正在返回基地加油": "전차 지원 기지 복귀 후 급유 예정",
        "坦克支援正在返回基地": "전차 지원 기지 복귀 중",
        "坦克支援目前正在加油，暂时无法出动": "전차 지원 급유 중 · 출동 불가",
        "坦克支援目前正在加油，暫時無法出動": "전차 지원 급유 중 · 출동 불가",
        "坦克支援撤回": "전차 지원 철수 지시",
        "坦克支援正在撤回": "전차 지원 철수 중",
        "坦克支援已撤回": "전차 지원 철수 완료",
        "坦克支援已派遣": "전차 지원 출동 지시",
        "坦克支援正在部署": "전차 지원 배치 중",
        "坦克支援待命": "전차 지원 대기",
        "坦克支援暂时无法出动": "전차 지원 일시 출동 불가",
        "坦克支援暫時無法出動": "전차 지원 일시 출동 불가",
        "坦克正在赶来": "전차 이동 중",
        "坦克正在趕來": "전차 이동 중",
        "坦克现正赶来": "전차 이동 중",
        "坦克現正趕來": "전차 이동 중",
        "坦克正在前往": "전차 이동 중",
        "坦克正在抵达": "전차 현장 접근 중",
        "坦克正在抵達": "전차 현장 접근 중",
        "坦克正在抵达现场": "전차 현장 접근 중",
        "坦克正在抵達現場": "전차 현장 접근 중",
        "坦克正在到达现场": "전차 현장 접근 중",
        "坦克正在到達現場": "전차 현장 접근 중",
        "坦克正抵达现场": "전차 현장 접근 중",
        "坦克正抵達現場": "전차 현장 접근 중",
        "坦克已到达现场": "전차 현장 도착",
        "坦克已到達現場": "전차 현장 도착",
        "坦克已抵达现场": "전차 현장 도착",
        "坦克已抵達現場": "전차 현장 도착",
        "坦克已到场": "전차 현장 도착",
        "坦克已到場": "전차 현장 도착",
        "坦克目前正在加油": "전차 급유 중",
        "坦克正在加油": "전차 급유 중",
        "坦克正在降落加油": "전차 착륙 후 급유 중",
        "坦克正在返回基地加油": "전차 기지 복귀 후 급유 예정",
        "坦克正在返回基地": "전차 기지 복귀 중",
        "坦克目前正在加油，暂时无法出动": "전차 급유 중 · 출동 불가",
        "坦克目前正在加油，暫時無法出動": "전차 급유 중 · 출동 불가",
        "坦克撤回": "전차 철수 지시",
        "坦克正在撤回": "전차 철수 중",
        "坦克已撤回": "전차 철수 완료",
        "坦克已派遣": "전차 출동 지시",
        "坦克正在部署": "전차 배치 중",
        "坦克待命": "전차 대기",
        "坦克暂时无法出动": "전차 일시 출동 불가",
        "坦克暫時無法出動": "전차 일시 출동 불가",
        "装甲单位正在赶来": "장갑 병력 이동 중",
        "装甲单位正在趕來": "장갑 병력 이동 중",
        "装甲单位现正赶来": "장갑 병력 이동 중",
        "装甲单位現正趕來": "장갑 병력 이동 중",
        "装甲单位正在前往": "장갑 병력 이동 중",
        "装甲单位正在抵达": "장갑 병력 현장 접근 중",
        "装甲单位正在抵達": "장갑 병력 현장 접근 중",
        "装甲单位正在抵达现场": "장갑 병력 현장 접근 중",
        "装甲单位正在抵達現場": "장갑 병력 현장 접근 중",
        "装甲单位正在到达现场": "장갑 병력 현장 접근 중",
        "装甲单位正在到達現場": "장갑 병력 현장 접근 중",
        "装甲单位正抵达现场": "장갑 병력 현장 접근 중",
        "装甲单位正抵達現場": "장갑 병력 현장 접근 중",
        "装甲单位已到达现场": "장갑 병력 현장 도착",
        "装甲单位已到達現場": "장갑 병력 현장 도착",
        "装甲单位已抵达现场": "장갑 병력 현장 도착",
        "装甲单位已抵達現場": "장갑 병력 현장 도착",
        "装甲单位已到场": "장갑 병력 현장 도착",
        "装甲单位已到場": "장갑 병력 현장 도착",
        "装甲单位目前正在加油": "장갑 병력 급유 중",
        "装甲单位正在加油": "장갑 병력 급유 중",
        "装甲单位正在降落加油": "장갑 병력 착륙 후 급유 중",
        "装甲单位正在返回基地加油": "장갑 병력 기지 복귀 후 급유 예정",
        "装甲单位正在返回基地": "장갑 병력 기지 복귀 중",
        "装甲单位目前正在加油，暂时无法出动": "장갑 병력 급유 중 · 출동 불가",
        "装甲单位目前正在加油，暫時無法出動": "장갑 병력 급유 중 · 출동 불가",
        "装甲单位撤回": "장갑 병력 철수 지시",
        "装甲单位正在撤回": "장갑 병력 철수 중",
        "装甲单位已撤回": "장갑 병력 철수 완료",
        "装甲单位已派遣": "장갑 병력 출동 지시",
        "装甲单位正在部署": "장갑 병력 배치 중",
        "装甲单位待命": "장갑 병력 대기",
        "装甲单位暂时无法出动": "장갑 병력 일시 출동 불가",
        "装甲单位暫時無法出動": "장갑 병력 일시 출동 불가",
        "裝甲單位正在赶来": "장갑 병력 이동 중",
        "裝甲單位正在趕來": "장갑 병력 이동 중",
        "裝甲單位现正赶来": "장갑 병력 이동 중",
        "裝甲單位現正趕來": "장갑 병력 이동 중",
        "裝甲單位正在前往": "장갑 병력 이동 중",
        "裝甲單位正在抵达": "장갑 병력 현장 접근 중",
        "裝甲單位正在抵達": "장갑 병력 현장 접근 중",
        "裝甲單位正在抵达现场": "장갑 병력 현장 접근 중",
        "裝甲單位正在抵達現場": "장갑 병력 현장 접근 중",
        "裝甲單位正在到达现场": "장갑 병력 현장 접근 중",
        "裝甲單位正在到達現場": "장갑 병력 현장 접근 중",
        "裝甲單位正抵达现场": "장갑 병력 현장 접근 중",
        "裝甲單位正抵達現場": "장갑 병력 현장 접근 중",
        "裝甲單位已到达现场": "장갑 병력 현장 도착",
        "裝甲單位已到達現場": "장갑 병력 현장 도착",
        "裝甲單位已抵达现场": "장갑 병력 현장 도착",
        "裝甲單位已抵達現場": "장갑 병력 현장 도착",
        "裝甲單位已到场": "장갑 병력 현장 도착",
        "裝甲單位已到場": "장갑 병력 현장 도착",
        "裝甲單位目前正在加油": "장갑 병력 급유 중",
        "裝甲單位正在加油": "장갑 병력 급유 중",
        "裝甲單位正在降落加油": "장갑 병력 착륙 후 급유 중",
        "裝甲單位正在返回基地加油": "장갑 병력 기지 복귀 후 급유 예정",
        "裝甲單位正在返回基地": "장갑 병력 기지 복귀 중",
        "裝甲單位目前正在加油，暂时无法出动": "장갑 병력 급유 중 · 출동 불가",
        "裝甲單位目前正在加油，暫時無法出動": "장갑 병력 급유 중 · 출동 불가",
        "裝甲單位撤回": "장갑 병력 철수 지시",
        "裝甲單位正在撤回": "장갑 병력 철수 중",
        "裝甲單位已撤回": "장갑 병력 철수 완료",
        "裝甲單位已派遣": "장갑 병력 출동 지시",
        "裝甲單位正在部署": "장갑 병력 배치 중",
        "裝甲單位待命": "장갑 병력 대기",
        "裝甲單位暂时无法出动": "장갑 병력 일시 출동 불가",
        "裝甲單位暫時無法出動": "장갑 병력 일시 출동 불가",
        "装甲运兵车正在赶来": "병력 수송 장갑차 이동 중",
        "装甲运兵车正在趕來": "병력 수송 장갑차 이동 중",
        "装甲运兵车现正赶来": "병력 수송 장갑차 이동 중",
        "装甲运兵车現正趕來": "병력 수송 장갑차 이동 중",
        "装甲运兵车正在前往": "병력 수송 장갑차 이동 중",
        "装甲运兵车正在抵达": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正在抵達": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正在抵达现场": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正在抵達現場": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正在到达现场": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正在到達現場": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正抵达现场": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车正抵達現場": "병력 수송 장갑차 현장 접근 중",
        "装甲运兵车已到达现场": "병력 수송 장갑차 현장 도착",
        "装甲运兵车已到達現場": "병력 수송 장갑차 현장 도착",
        "装甲运兵车已抵达现场": "병력 수송 장갑차 현장 도착",
        "装甲运兵车已抵達現場": "병력 수송 장갑차 현장 도착",
        "装甲运兵车已到场": "병력 수송 장갑차 현장 도착",
        "装甲运兵车已到場": "병력 수송 장갑차 현장 도착",
        "装甲运兵车目前正在加油": "병력 수송 장갑차 급유 중",
        "装甲运兵车正在加油": "병력 수송 장갑차 급유 중",
        "装甲运兵车正在降落加油": "병력 수송 장갑차 착륙 후 급유 중",
        "装甲运兵车正在返回基地加油": "병력 수송 장갑차 기지 복귀 후 급유 예정",
        "装甲运兵车正在返回基地": "병력 수송 장갑차 기지 복귀 중",
        "装甲运兵车目前正在加油，暂时无法出动": "병력 수송 장갑차 급유 중 · 출동 불가",
        "装甲运兵车目前正在加油，暫時無法出動": "병력 수송 장갑차 급유 중 · 출동 불가",
        "装甲运兵车撤回": "병력 수송 장갑차 철수 지시",
        "装甲运兵车正在撤回": "병력 수송 장갑차 철수 중",
        "装甲运兵车已撤回": "병력 수송 장갑차 철수 완료",
        "装甲运兵车已派遣": "병력 수송 장갑차 출동 지시",
        "装甲运兵车正在部署": "병력 수송 장갑차 배치 중",
        "装甲运兵车待命": "병력 수송 장갑차 대기",
        "装甲运兵车暂时无法出动": "병력 수송 장갑차 일시 출동 불가",
        "装甲运兵车暫時無法出動": "병력 수송 장갑차 일시 출동 불가",
        "裝甲運兵車正在赶来": "병력 수송 장갑차 이동 중",
        "裝甲運兵車正在趕來": "병력 수송 장갑차 이동 중",
        "裝甲運兵車现正赶来": "병력 수송 장갑차 이동 중",
        "裝甲運兵車現正趕來": "병력 수송 장갑차 이동 중",
        "裝甲運兵車正在前往": "병력 수송 장갑차 이동 중",
        "裝甲運兵車正在抵达": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正在抵達": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正在抵达现场": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正在抵達現場": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正在到达现场": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正在到達現場": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正抵达现场": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車正抵達現場": "병력 수송 장갑차 현장 접근 중",
        "裝甲運兵車已到达现场": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車已到達現場": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車已抵达现场": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車已抵達現場": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車已到场": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車已到場": "병력 수송 장갑차 현장 도착",
        "裝甲運兵車目前正在加油": "병력 수송 장갑차 급유 중",
        "裝甲運兵車正在加油": "병력 수송 장갑차 급유 중",
        "裝甲運兵車正在降落加油": "병력 수송 장갑차 착륙 후 급유 중",
        "裝甲運兵車正在返回基地加油": "병력 수송 장갑차 기지 복귀 후 급유 예정",
        "裝甲運兵車正在返回基地": "병력 수송 장갑차 기지 복귀 중",
        "裝甲運兵車目前正在加油，暂时无法出动": "병력 수송 장갑차 급유 중 · 출동 불가",
        "裝甲運兵車目前正在加油，暫時無法出動": "병력 수송 장갑차 급유 중 · 출동 불가",
        "裝甲運兵車撤回": "병력 수송 장갑차 철수 지시",
        "裝甲運兵車正在撤回": "병력 수송 장갑차 철수 중",
        "裝甲運兵車已撤回": "병력 수송 장갑차 철수 완료",
        "裝甲運兵車已派遣": "병력 수송 장갑차 출동 지시",
        "裝甲運兵車正在部署": "병력 수송 장갑차 배치 중",
        "裝甲運兵車待命": "병력 수송 장갑차 대기",
        "裝甲運兵車暂时无法出动": "병력 수송 장갑차 일시 출동 불가",
        "裝甲運兵車暫時無法出動": "병력 수송 장갑차 일시 출동 불가",
        "增援力量正在赶来": "증원 병력 이동 중",
        "增援力量正在趕來": "증원 병력 이동 중",
        "增援力量现正赶来": "증원 병력 이동 중",
        "增援力量現正趕來": "증원 병력 이동 중",
        "增援力量正在前往": "증원 병력 이동 중",
        "增援力量正在抵达": "증원 병력 현장 접근 중",
        "增援力量正在抵達": "증원 병력 현장 접근 중",
        "增援力量正在抵达现场": "증원 병력 현장 접근 중",
        "增援力量正在抵達現場": "증원 병력 현장 접근 중",
        "增援力量正在到达现场": "증원 병력 현장 접근 중",
        "增援力量正在到達現場": "증원 병력 현장 접근 중",
        "增援力量正抵达现场": "증원 병력 현장 접근 중",
        "增援力量正抵達現場": "증원 병력 현장 접근 중",
        "增援力量已到达现场": "증원 병력 현장 도착",
        "增援力量已到達現場": "증원 병력 현장 도착",
        "增援力量已抵达现场": "증원 병력 현장 도착",
        "增援力量已抵達現場": "증원 병력 현장 도착",
        "增援力量已到场": "증원 병력 현장 도착",
        "增援力量已到場": "증원 병력 현장 도착",
        "增援力量目前正在加油": "증원 병력 급유 중",
        "增援力量正在加油": "증원 병력 급유 중",
        "增援力量正在降落加油": "증원 병력 착륙 후 급유 중",
        "增援力量正在返回基地加油": "증원 병력 기지 복귀 후 급유 예정",
        "增援力量正在返回基地": "증원 병력 기지 복귀 중",
        "增援力量目前正在加油，暂时无法出动": "증원 병력 급유 중 · 출동 불가",
        "增援力量目前正在加油，暫時無法出動": "증원 병력 급유 중 · 출동 불가",
        "增援力量撤回": "증원 병력 철수 지시",
        "增援力量正在撤回": "증원 병력 철수 중",
        "增援力量已撤回": "증원 병력 철수 완료",
        "增援力量已派遣": "증원 병력 출동 지시",
        "增援力量正在部署": "증원 병력 배치 중",
        "增援力量待命": "증원 병력 대기",
        "增援力量暂时无法出动": "증원 병력 일시 출동 불가",
        "增援力量暫時無法出動": "증원 병력 일시 출동 불가",
        "增援兵力正在赶来": "증원 병력 이동 중",
        "增援兵力正在趕來": "증원 병력 이동 중",
        "增援兵力现正赶来": "증원 병력 이동 중",
        "增援兵力現正趕來": "증원 병력 이동 중",
        "增援兵力正在前往": "증원 병력 이동 중",
        "增援兵力正在抵达": "증원 병력 현장 접근 중",
        "增援兵力正在抵達": "증원 병력 현장 접근 중",
        "增援兵力正在抵达现场": "증원 병력 현장 접근 중",
        "增援兵力正在抵達現場": "증원 병력 현장 접근 중",
        "增援兵力正在到达现场": "증원 병력 현장 접근 중",
        "增援兵力正在到達現場": "증원 병력 현장 접근 중",
        "增援兵力正抵达现场": "증원 병력 현장 접근 중",
        "增援兵力正抵達現場": "증원 병력 현장 접근 중",
        "增援兵力已到达现场": "증원 병력 현장 도착",
        "增援兵力已到達現場": "증원 병력 현장 도착",
        "增援兵力已抵达现场": "증원 병력 현장 도착",
        "增援兵力已抵達現場": "증원 병력 현장 도착",
        "增援兵力已到场": "증원 병력 현장 도착",
        "增援兵力已到場": "증원 병력 현장 도착",
        "增援兵力目前正在加油": "증원 병력 급유 중",
        "增援兵力正在加油": "증원 병력 급유 중",
        "增援兵力正在降落加油": "증원 병력 착륙 후 급유 중",
        "增援兵力正在返回基地加油": "증원 병력 기지 복귀 후 급유 예정",
        "增援兵力正在返回基地": "증원 병력 기지 복귀 중",
        "增援兵力目前正在加油，暂时无法出动": "증원 병력 급유 중 · 출동 불가",
        "增援兵力目前正在加油，暫時無法出動": "증원 병력 급유 중 · 출동 불가",
        "增援兵力撤回": "증원 병력 철수 지시",
        "增援兵力正在撤回": "증원 병력 철수 중",
        "增援兵力已撤回": "증원 병력 철수 완료",
        "增援兵力已派遣": "증원 병력 출동 지시",
        "增援兵力正在部署": "증원 병력 배치 중",
        "增援兵力待命": "증원 병력 대기",
        "增援兵力暂时无法出动": "증원 병력 일시 출동 불가",
        "增援兵力暫時無法出動": "증원 병력 일시 출동 불가",
        "所有出警单位正在赶来": "전 출동 병력 이동 중",
        "所有出警单位正在趕來": "전 출동 병력 이동 중",
        "所有出警单位现正赶来": "전 출동 병력 이동 중",
        "所有出警单位現正趕來": "전 출동 병력 이동 중",
        "所有出警单位正在前往": "전 출동 병력 이동 중",
        "所有出警单位正在抵达": "전 출동 병력 현장 접근 중",
        "所有出警单位正在抵達": "전 출동 병력 현장 접근 중",
        "所有出警单位正在抵达现场": "전 출동 병력 현장 접근 중",
        "所有出警单位正在抵達現場": "전 출동 병력 현장 접근 중",
        "所有出警单位正在到达现场": "전 출동 병력 현장 접근 중",
        "所有出警单位正在到達現場": "전 출동 병력 현장 접근 중",
        "所有出警单位正抵达现场": "전 출동 병력 현장 접근 중",
        "所有出警单位正抵達現場": "전 출동 병력 현장 접근 중",
        "所有出警单位已到达现场": "전 출동 병력 현장 도착",
        "所有出警单位已到達現場": "전 출동 병력 현장 도착",
        "所有出警单位已抵达现场": "전 출동 병력 현장 도착",
        "所有出警单位已抵達現場": "전 출동 병력 현장 도착",
        "所有出警单位已到场": "전 출동 병력 현장 도착",
        "所有出警单位已到場": "전 출동 병력 현장 도착",
        "所有出警单位目前正在加油": "전 출동 병력 급유 중",
        "所有出警单位正在加油": "전 출동 병력 급유 중",
        "所有出警单位正在降落加油": "전 출동 병력 착륙 후 급유 중",
        "所有出警单位正在返回基地加油": "전 출동 병력 기지 복귀 후 급유 예정",
        "所有出警单位正在返回基地": "전 출동 병력 기지 복귀 중",
        "所有出警单位目前正在加油，暂时无法出动": "전 출동 병력 급유 중 · 출동 불가",
        "所有出警单位目前正在加油，暫時無法出動": "전 출동 병력 급유 중 · 출동 불가",
        "所有出警单位正在撤回": "전 출동 병력 철수 중",
        "所有出警单位已撤回": "전 출동 병력 철수 완료",
        "所有出警单位已派遣": "전 출동 병력 출동 지시",
        "所有出警单位正在部署": "전 출동 병력 배치 중",
        "所有出警单位待命": "전 출동 병력 대기",
        "所有出警单位暂时无法出动": "전 출동 병력 일시 출동 불가",
        "所有出警单位暫時無法出動": "전 출동 병력 일시 출동 불가",
        "所有出警單位正在赶来": "전 출동 병력 이동 중",
        "所有出警單位正在趕來": "전 출동 병력 이동 중",
        "所有出警單位现正赶来": "전 출동 병력 이동 중",
        "所有出警單位現正趕來": "전 출동 병력 이동 중",
        "所有出警單位正在前往": "전 출동 병력 이동 중",
        "所有出警單位正在抵达": "전 출동 병력 현장 접근 중",
        "所有出警單位正在抵達": "전 출동 병력 현장 접근 중",
        "所有出警單位正在抵达现场": "전 출동 병력 현장 접근 중",
        "所有出警單位正在抵達現場": "전 출동 병력 현장 접근 중",
        "所有出警單位正在到达现场": "전 출동 병력 현장 접근 중",
        "所有出警單位正在到達現場": "전 출동 병력 현장 접근 중",
        "所有出警單位正抵达现场": "전 출동 병력 현장 접근 중",
        "所有出警單位正抵達現場": "전 출동 병력 현장 접근 중",
        "所有出警單位已到达现场": "전 출동 병력 현장 도착",
        "所有出警單位已到達現場": "전 출동 병력 현장 도착",
        "所有出警單位已抵达现场": "전 출동 병력 현장 도착",
        "所有出警單位已抵達現場": "전 출동 병력 현장 도착",
        "所有出警單位已到场": "전 출동 병력 현장 도착",
        "所有出警單位已到場": "전 출동 병력 현장 도착",
        "所有出警單位目前正在加油": "전 출동 병력 급유 중",
        "所有出警單位正在加油": "전 출동 병력 급유 중",
        "所有出警單位正在降落加油": "전 출동 병력 착륙 후 급유 중",
        "所有出警單位正在返回基地加油": "전 출동 병력 기지 복귀 후 급유 예정",
        "所有出警單位正在返回基地": "전 출동 병력 기지 복귀 중",
        "所有出警單位目前正在加油，暂时无法出动": "전 출동 병력 급유 중 · 출동 불가",
        "所有出警單位目前正在加油，暫時無法出動": "전 출동 병력 급유 중 · 출동 불가",
        "所有出警單位正在撤回": "전 출동 병력 철수 중",
        "所有出警單位已撤回": "전 출동 병력 철수 완료",
        "所有出警單位已派遣": "전 출동 병력 출동 지시",
        "所有出警單位正在部署": "전 출동 병력 배치 중",
        "所有出警單位待命": "전 출동 병력 대기",
        "所有出警單位暂时无法出动": "전 출동 병력 일시 출동 불가",
        "所有出警單位暫時無法出動": "전 출동 병력 일시 출동 불가",
        "各单位正在赶来": "전 병력 이동 중",
        "各单位正在趕來": "전 병력 이동 중",
        "各单位现正赶来": "전 병력 이동 중",
        "各单位現正趕來": "전 병력 이동 중",
        "各单位正在前往": "전 병력 이동 중",
        "各单位正在抵达": "전 병력 현장 접근 중",
        "各单位正在抵達": "전 병력 현장 접근 중",
        "各单位正在抵达现场": "전 병력 현장 접근 중",
        "各单位正在抵達現場": "전 병력 현장 접근 중",
        "各单位正在到达现场": "전 병력 현장 접근 중",
        "各单位正在到達現場": "전 병력 현장 접근 중",
        "各单位正抵达现场": "전 병력 현장 접근 중",
        "各单位正抵達現場": "전 병력 현장 접근 중",
        "各单位已到达现场": "전 병력 현장 도착",
        "各单位已到達現場": "전 병력 현장 도착",
        "各单位已抵达现场": "전 병력 현장 도착",
        "各单位已抵達現場": "전 병력 현장 도착",
        "各单位已到场": "전 병력 현장 도착",
        "各单位已到場": "전 병력 현장 도착",
        "各单位目前正在加油": "전 병력 급유 중",
        "各单位正在加油": "전 병력 급유 중",
        "各单位正在降落加油": "전 병력 착륙 후 급유 중",
        "各单位正在返回基地加油": "전 병력 기지 복귀 후 급유 예정",
        "各单位正在返回基地": "전 병력 기지 복귀 중",
        "各单位目前正在加油，暂时无法出动": "전 병력 급유 중 · 출동 불가",
        "各单位目前正在加油，暫時無法出動": "전 병력 급유 중 · 출동 불가",
        "各单位正在撤回": "전 병력 철수 중",
        "各单位已撤回": "전 병력 철수 완료",
        "各单位已派遣": "전 병력 출동 지시",
        "各单位正在部署": "전 병력 배치 중",
        "各单位待命": "전 병력 대기",
        "各单位暂时无法出动": "전 병력 일시 출동 불가",
        "各单位暫時無法出動": "전 병력 일시 출동 불가",
        "各單位正在赶来": "전 병력 이동 중",
        "各單位正在趕來": "전 병력 이동 중",
        "各單位现正赶来": "전 병력 이동 중",
        "各單位現正趕來": "전 병력 이동 중",
        "各單位正在前往": "전 병력 이동 중",
        "各單位正在抵达": "전 병력 현장 접근 중",
        "各單位正在抵達": "전 병력 현장 접근 중",
        "各單位正在抵达现场": "전 병력 현장 접근 중",
        "各單位正在抵達現場": "전 병력 현장 접근 중",
        "各單位正在到达现场": "전 병력 현장 접근 중",
        "各單位正在到達現場": "전 병력 현장 접근 중",
        "各單位正抵达现场": "전 병력 현장 접근 중",
        "各單位正抵達現場": "전 병력 현장 접근 중",
        "各單位已到达现场": "전 병력 현장 도착",
        "各單位已到達現場": "전 병력 현장 도착",
        "各單位已抵达现场": "전 병력 현장 도착",
        "各單位已抵達現場": "전 병력 현장 도착",
        "各單位已到场": "전 병력 현장 도착",
        "各單位已到場": "전 병력 현장 도착",
        "各單位目前正在加油": "전 병력 급유 중",
        "各單位正在加油": "전 병력 급유 중",
        "各單位正在降落加油": "전 병력 착륙 후 급유 중",
        "各單位正在返回基地加油": "전 병력 기지 복귀 후 급유 예정",
        "各單位正在返回基地": "전 병력 기지 복귀 중",
        "各單位目前正在加油，暂时无法出动": "전 병력 급유 중 · 출동 불가",
        "各單位目前正在加油，暫時無法出動": "전 병력 급유 중 · 출동 불가",
        "各單位正在撤回": "전 병력 철수 중",
        "各單位已撤回": "전 병력 철수 완료",
        "各單位已派遣": "전 병력 출동 지시",
        "各單位正在部署": "전 병력 배치 중",
        "各單位待命": "전 병력 대기",
        "各單位暂时无法出动": "전 병력 일시 출동 불가",
        "各單位暫時無法出動": "전 병력 일시 출동 불가",
        "海岸警卫队支援正在赶来": "해안경비대 지원 이동 중",
        "海岸警卫队支援正在趕來": "해안경비대 지원 이동 중",
        "海岸警卫队支援现正赶来": "해안경비대 지원 이동 중",
        "海岸警卫队支援現正趕來": "해안경비대 지원 이동 중",
        "海岸警卫队支援正在前往": "해안경비대 지원 이동 중",
        "海岸警卫队支援正在抵达": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正在抵達": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正在抵达现场": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正在抵達現場": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正在到达现场": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正在到達現場": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正抵达现场": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援正抵達現場": "해안경비대 지원 현장 접근 중",
        "海岸警卫队支援已到达现场": "해안경비대 지원 현장 도착",
        "海岸警卫队支援已到達現場": "해안경비대 지원 현장 도착",
        "海岸警卫队支援已抵达现场": "해안경비대 지원 현장 도착",
        "海岸警卫队支援已抵達現場": "해안경비대 지원 현장 도착",
        "海岸警卫队支援已到场": "해안경비대 지원 현장 도착",
        "海岸警卫队支援已到場": "해안경비대 지원 현장 도착",
        "海岸警卫队支援目前正在加油": "해안경비대 지원 급유 중",
        "海岸警卫队支援正在加油": "해안경비대 지원 급유 중",
        "海岸警卫队支援正在降落加油": "해안경비대 지원 착륙 후 급유 중",
        "海岸警卫队支援正在返回基地加油": "해안경비대 지원 기지 복귀 후 급유 예정",
        "海岸警卫队支援正在返回基地": "해안경비대 지원 기지 복귀 중",
        "海岸警卫队支援目前正在加油，暂时无法出动": "해안경비대 지원 급유 중 · 출동 불가",
        "海岸警卫队支援目前正在加油，暫時無法出動": "해안경비대 지원 급유 중 · 출동 불가",
        "海岸警卫队支援撤回": "해안경비대 지원 철수 지시",
        "海岸警卫队支援正在撤回": "해안경비대 지원 철수 중",
        "海岸警卫队支援已撤回": "해안경비대 지원 철수 완료",
        "海岸警卫队支援已派遣": "해안경비대 지원 출동 지시",
        "海岸警卫队支援正在部署": "해안경비대 지원 배치 중",
        "海岸警卫队支援待命": "해안경비대 지원 대기",
        "海岸警卫队支援暂时无法出动": "해안경비대 지원 일시 출동 불가",
        "海岸警卫队支援暫時無法出動": "해안경비대 지원 일시 출동 불가",
        "海岸警衛隊支援正在赶来": "해안경비대 지원 이동 중",
        "海岸警衛隊支援正在趕來": "해안경비대 지원 이동 중",
        "海岸警衛隊支援现正赶来": "해안경비대 지원 이동 중",
        "海岸警衛隊支援現正趕來": "해안경비대 지원 이동 중",
        "海岸警衛隊支援正在前往": "해안경비대 지원 이동 중",
        "海岸警衛隊支援正在抵达": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正在抵達": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正在抵达现场": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正在抵達現場": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正在到达现场": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正在到達現場": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正抵达现场": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援正抵達現場": "해안경비대 지원 현장 접근 중",
        "海岸警衛隊支援已到达现场": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援已到達現場": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援已抵达现场": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援已抵達現場": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援已到场": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援已到場": "해안경비대 지원 현장 도착",
        "海岸警衛隊支援目前正在加油": "해안경비대 지원 급유 중",
        "海岸警衛隊支援正在加油": "해안경비대 지원 급유 중",
        "海岸警衛隊支援正在降落加油": "해안경비대 지원 착륙 후 급유 중",
        "海岸警衛隊支援正在返回基地加油": "해안경비대 지원 기지 복귀 후 급유 예정",
        "海岸警衛隊支援正在返回基地": "해안경비대 지원 기지 복귀 중",
        "海岸警衛隊支援目前正在加油，暂时无法出动": "해안경비대 지원 급유 중 · 출동 불가",
        "海岸警衛隊支援目前正在加油，暫時無法出動": "해안경비대 지원 급유 중 · 출동 불가",
        "海岸警衛隊支援撤回": "해안경비대 지원 철수 지시",
        "海岸警衛隊支援正在撤回": "해안경비대 지원 철수 중",
        "海岸警衛隊支援已撤回": "해안경비대 지원 철수 완료",
        "海岸警衛隊支援已派遣": "해안경비대 지원 출동 지시",
        "海岸警衛隊支援正在部署": "해안경비대 지원 배치 중",
        "海岸警衛隊支援待命": "해안경비대 지원 대기",
        "海岸警衛隊支援暂时无法出动": "해안경비대 지원 일시 출동 불가",
        "海岸警衛隊支援暫時無法出動": "해안경비대 지원 일시 출동 불가",
        "military support en route": "군 지원 이동 중",
        "military support arriving on scene": "군 지원 현장 접근 중",
        "military support on scene": "군 지원 현장 도착",
        "military support refueling": "군 지원 급유 중",
        "military support returning to base": "군 지원 기지 복귀 중",
        "military support unavailable": "군 지원 지원 불가",
        "military reinforcements en route": "군 증원 병력 이동 중",
        "military reinforcements arriving on scene": "군 증원 병력 현장 접근 중",
        "military reinforcements on scene": "군 증원 병력 현장 도착",
        "military reinforcements refueling": "군 증원 병력 급유 중",
        "military reinforcements returning to base": "군 증원 병력 기지 복귀 중",
        "military reinforcements unavailable": "군 증원 병력 지원 불가",
        "sniper support en route": "저격수 지원 이동 중",
        "sniper support arriving on scene": "저격수 지원 현장 접근 중",
        "sniper support on scene": "저격수 지원 현장 도착",
        "sniper support refueling": "저격수 지원 급유 중",
        "sniper support returning to base": "저격수 지원 기지 복귀 중",
        "sniper support unavailable": "저격수 지원 지원 불가",
        "tank support en route": "전차 지원 이동 중",
        "tank support arriving on scene": "전차 지원 현장 접근 중",
        "tank support on scene": "전차 지원 현장 도착",
        "tank support refueling": "전차 지원 급유 중",
        "tank support returning to base": "전차 지원 기지 복귀 중",
        "tank support unavailable": "전차 지원 지원 불가",
        "armored units en route": "장갑 병력 이동 중",
        "armored units arriving on scene": "장갑 병력 현장 접근 중",
        "armored units on scene": "장갑 병력 현장 도착",
        "armored units refueling": "장갑 병력 급유 중",
        "armored units returning to base": "장갑 병력 기지 복귀 중",
        "armored units unavailable": "장갑 병력 지원 불가",
        "reinforcements en route": "증원 병력 이동 중",
        "reinforcements arriving on scene": "증원 병력 현장 접근 중",
        "reinforcements on scene": "증원 병력 현장 도착",
        "reinforcements refueling": "증원 병력 급유 중",
        "reinforcements returning to base": "증원 병력 기지 복귀 중",
        "reinforcements unavailable": "증원 병력 지원 불가",
        "coastguard support en route": "해안경비대 지원 이동 중",
        "coastguard support arriving on scene": "해안경비대 지원 현장 접근 중",
        "coastguard support on scene": "해안경비대 지원 현장 도착",
        "coastguard support refueling": "해안경비대 지원 급유 중",
        "coastguard support returning to base": "해안경비대 지원 기지 복귀 중",
        "coastguard support unavailable": "해안경비대 지원 지원 불가",
        "coast guard support en route": "해안경비대 지원 이동 중",
        "coast guard support arriving on scene": "해안경비대 지원 현장 접근 중",
        "coast guard support on scene": "해안경비대 지원 현장 도착",
        "coast guard support refueling": "해안경비대 지원 급유 중",
        "coast guard support returning to base": "해안경비대 지원 기지 복귀 중",
        "coast guard support unavailable": "해안경비대 지원 지원 불가",
        "apc reinforcements en route": "장갑차 증원 병력 이동 중",
        "apc reinforcements arriving on scene": "장갑차 증원 병력 현장 접근 중",
        "apc reinforcements on scene": "장갑차 증원 병력 현장 도착",
        "apc reinforcements refueling": "장갑차 증원 병력 급유 중",
        "apc reinforcements returning to base": "장갑차 증원 병력 기지 복귀 중",
        "apc reinforcements unavailable": "장갑차 증원 병력 지원 불가",
        "嫌犯可能持械": "용의자 무기 소지 가능성",
        "多名嫌犯可能持械": "다수 용의자 무기 소지 가능성",
        "嫌犯可能携带武器": "용의자 무기 소지 가능성",
        "多名嫌犯可能携带武器": "다수 용의자 무기 소지 가능성",
        "已确认嫌犯持械": "용의자 무기 소지 확인",
        "已确认多名嫌犯持械": "다수 용의자 무기 소지 확인",
        "嫌犯持有武器": "용의자 무기 소지",
        "多名嫌犯持有武器": "다수 용의자 무기 소지",
        "未确认是否持械": "무기 소지 여부 미확인",
        "确认持械": "무기 소지 확인",
        "可能持械": "무기 소지 가능성",
        "追踪信号已停止更新": "추적 신호 갱신 중단",
        "追踪器信号丢失": "추적기 신호 끊김",
        "已失去被盗车辆的追踪器信号": "도난 차량 추적기 신호 끊김",
        "已重新收到追踪器信号": "추적기 신호 재수신",
        "追踪器信号恢复": "추적기 신호 복구",
        "追踪器信号正常": "추적기 신호 정상",
        "追踪器位置更新": "추적기 위치 갱신",
        "信号已恢复": "신호 복구",
        "信号中断": "신호 끊김",
        "多名嫌犯已分头逃跑": "다수 용의자 분산 도주",
        "多名嫌犯已经分开": "다수 용의자 분산 이동",
        "分头逃跑": "분산 도주",
        "嫌犯已分散": "용의자 분산 이동",
        "嫌犯身份已确认": "용의자 신원 확인",
        "身份未确认": "신원 미확인",
        "已目视确认嫌犯": "용의자 목격 확인",
        "未看见目标": "목표 미확인",
        "未发现目标": "목표 미발견",
        "继续搜查": "수색 계속",
        "扩大搜索范围": "수색 범위 확대",
        "已失去目视": "용의자 놓침",
        "犯罪嫌疑人": "용의자",
        "多名犯罪嫌疑人": "다수 용의자",
        "嫌犯可能持械，确认结果稍后通报": "용의자 무기 소지 가능성 · 확인 결과 추후 통보",
        "多名嫌犯可能持械，确认结果稍后通报": "다수 용의자 무기 소지 가능성 · 확인 결과 추후 통보",
        "嫌犯可能持械，正在设法确认": "용의자 무기 소지 가능성 · 확인 중",
        "多名嫌犯可能持械，正在设法确认": "다수 용의자 무기 소지 가능성 · 확인 중",
        "接报嫌犯可能携带武器，请等待确认": "용의자 무기 소지 가능성 신고 · 확인 대기",
        "接报多名嫌犯可能携带武器，请等待确认": "다수 용의자 무기 소지 가능성 신고 · 확인 대기",
        "已确认嫌犯持械，接近时保持谨慎": "용의자 무기 소지 확인 · 접근 주의",
        "已确认多名嫌犯持械，接近时保持谨慎": "다수 용의자 무기 소지 확인 · 접근 주의",
        "追踪信号已恢复，等待进一步信息": "추적 신호 복구 · 추가 정보 대기",
        "已重新收到追踪器信号。请等待进一步消息": "추적기 신호 재수신 · 추가 정보 대기",
        "嫌犯分开行动": "용의자 분산 이동",
        "两名嫌犯分头行动": "용의자 2명 분산 이동",
        "单名嫌犯": "용의자 1명",
        "一人": "1명",
        "两人": "2명",
        "weapon confirmed": "무기 소지 확인",
        "armed suspect": "무장 용의자",
        "suspect may be armed": "용의자 무기 소지 가능성",
        "tracker signal no longer updating": "추적 신호 갱신 중단",
        "suspects split up": "용의자 분산 이동",
        "嫌犯可能攜帶武器": "용의자 무기 소지 가능성",
        "多名嫌犯可能攜帶武器": "다수 용의자 무기 소지 가능성",
        "已確認嫌犯持械": "용의자 무기 소지 확인",
        "已確認多名嫌犯持械": "다수 용의자 무기 소지 확인",
        "追蹤信號已停止更新": "추적 신호 갱신 중단",
        "追蹤器信號丟失": "추적기 신호 끊김",
        "已重新收到追蹤器信號": "추적기 신호 재수신",
        "多名嫌犯已分頭逃跑": "다수 용의자 분산 도주",
        "身分不明": "신원 미확인",
        "身分已確認": "신원 확인",
        "繼續搜尋": "수색 계속",
        "擴大搜尋範圍": "수색 범위 확대",
        "停止搜尋": "수색 중단",
        "未發現目標": "목표 미발견",
        "已失去目視": "용의자 놓침",
        "未確認是否持械": "무기 소지 여부 미확인",
        "確認持械": "무기 소지 확인",
        "刀具": "칼",
        "持有刀具": "칼 소지",
        "持刀具": "칼 소지",
        "嫌犯携带刀具": "용의자 칼 소지",
        "嫌犯持有刀具": "용의자 칼 소지",
        "多名嫌犯携带刀具": "다수 용의자 칼 소지",
        "多名嫌犯持有刀具": "다수 용의자 칼 소지",
        "可能携带刀具": "칼 소지 가능성",
        "疑似携带刀具": "칼 소지 의심",
        "确认携带刀具": "칼 소지 확인",
        "已确认携带刀具": "칼 소지 확인",
        "火箭筒": "RPG",
        "携带火箭筒": "RPG 소지",
        "持有火箭筒": "RPG 소지",
        "持火箭筒": "RPG 소지",
        "嫌犯携带火箭筒": "용의자 RPG 소지",
        "嫌犯持有火箭筒": "용의자 RPG 소지",
        "多名嫌犯携带火箭筒": "다수 용의자 RPG 소지",
        "多名嫌犯持有火箭筒": "다수 용의자 RPG 소지",
        "可能携带火箭筒": "RPG 소지 가능성",
        "疑似携带火箭筒": "RPG 소지 의심",
        "确认携带火箭筒": "RPG 소지 확인",
        "已确认携带火箭筒": "RPG 소지 확인",
        "榴弹发射器": "유탄 발사기",
        "携带榴弹发射器": "유탄 발사기 소지",
        "持有榴弹发射器": "유탄 발사기 소지",
        "持榴弹发射器": "유탄 발사기 소지",
        "嫌犯携带榴弹发射器": "용의자 유탄 발사기 소지",
        "嫌犯持有榴弹发射器": "용의자 유탄 발사기 소지",
        "多名嫌犯携带榴弹发射器": "다수 용의자 유탄 발사기 소지",
        "多名嫌犯持有榴弹发射器": "다수 용의자 유탄 발사기 소지",
        "可能携带榴弹发射器": "유탄 발사기 소지 가능성",
        "疑似携带榴弹发射器": "유탄 발사기 소지 의심",
        "确认携带榴弹发射器": "유탄 발사기 소지 확인",
        "已确认携带榴弹发射器": "유탄 발사기 소지 확인",
        "机枪": "기관총",
        "携带机枪": "기관총 소지",
        "持有机枪": "기관총 소지",
        "持机枪": "기관총 소지",
        "嫌犯携带机枪": "용의자 기관총 소지",
        "嫌犯持有机枪": "용의자 기관총 소지",
        "多名嫌犯携带机枪": "다수 용의자 기관총 소지",
        "多名嫌犯持有机枪": "다수 용의자 기관총 소지",
        "可能携带机枪": "기관총 소지 가능성",
        "疑似携带机枪": "기관총 소지 의심",
        "确认携带机枪": "기관총 소지 확인",
        "已确认携带机枪": "기관총 소지 확인",
        "狙击步枪": "저격 소총",
        "携带狙击步枪": "저격 소총 소지",
        "持有狙击步枪": "저격 소총 소지",
        "持狙击步枪": "저격 소총 소지",
        "嫌犯携带狙击步枪": "용의자 저격 소총 소지",
        "嫌犯持有狙击步枪": "용의자 저격 소총 소지",
        "多名嫌犯携带狙击步枪": "다수 용의자 저격 소총 소지",
        "多名嫌犯持有狙击步枪": "다수 용의자 저격 소총 소지",
        "可能携带狙击步枪": "저격 소총 소지 가능성",
        "疑似携带狙击步枪": "저격 소총 소지 의심",
        "确认携带狙击步枪": "저격 소총 소지 확인",
        "已确认携带狙击步枪": "저격 소총 소지 확인",
        "球棒": "야구 방망이",
        "携带球棒": "야구 방망이 소지",
        "持有球棒": "야구 방망이 소지",
        "持球棒": "야구 방망이 소지",
        "嫌犯携带球棒": "용의자 야구 방망이 소지",
        "嫌犯持有球棒": "용의자 야구 방망이 소지",
        "多名嫌犯携带球棒": "다수 용의자 야구 방망이 소지",
        "多名嫌犯持有球棒": "다수 용의자 야구 방망이 소지",
        "可能携带球棒": "야구 방망이 소지 가능성",
        "疑似携带球棒": "야구 방망이 소지 의심",
        "确认携带球棒": "야구 방망이 소지 확인",
        "已确认携带球棒": "야구 방망이 소지 확인",
        "重机枪": "중기관총",
        "携带重机枪": "중기관총 소지",
        "持有重机枪": "중기관총 소지",
        "持重机枪": "중기관총 소지",
        "嫌犯携带重机枪": "용의자 중기관총 소지",
        "嫌犯持有重机枪": "용의자 중기관총 소지",
        "多名嫌犯携带重机枪": "다수 용의자 중기관총 소지",
        "多名嫌犯持有重机枪": "다수 용의자 중기관총 소지",
        "可能携带重机枪": "중기관총 소지 가능성",
        "疑似携带重机枪": "중기관총 소지 의심",
        "确认携带重机枪": "중기관총 소지 확인",
        "已确认携带重机枪": "중기관총 소지 확인",
        "手枪": "권총",
        "携带手枪": "권총 소지",
        "持有手枪": "권총 소지",
        "持手枪": "권총 소지",
        "嫌犯携带手枪": "용의자 권총 소지",
        "嫌犯持有手枪": "용의자 권총 소지",
        "多名嫌犯携带手枪": "다수 용의자 권총 소지",
        "多名嫌犯持有手枪": "다수 용의자 권총 소지",
        "可能携带手枪": "권총 소지 가능성",
        "疑似携带手枪": "권총 소지 의심",
        "确认携带手枪": "권총 소지 확인",
        "已确认携带手枪": "권총 소지 확인",
        "步枪": "소총",
        "携带步枪": "소총 소지",
        "持有步枪": "소총 소지",
        "持步枪": "소총 소지",
        "嫌犯携带步枪": "용의자 소총 소지",
        "嫌犯持有步枪": "용의자 소총 소지",
        "多名嫌犯携带步枪": "다수 용의자 소총 소지",
        "多名嫌犯持有步枪": "다수 용의자 소총 소지",
        "可能携带步枪": "소총 소지 가능성",
        "疑似携带步枪": "소총 소지 의심",
        "确认携带步枪": "소총 소지 확인",
        "已确认携带步枪": "소총 소지 확인",
        "半自动枪械": "반자동 총기",
        "携带半自动枪械": "반자동 총기 소지",
        "持有半自动枪械": "반자동 총기 소지",
        "持半自动枪械": "반자동 총기 소지",
        "嫌犯携带半自动枪械": "용의자 반자동 총기 소지",
        "嫌犯持有半自动枪械": "용의자 반자동 총기 소지",
        "多名嫌犯携带半自动枪械": "다수 용의자 반자동 총기 소지",
        "多名嫌犯持有半自动枪械": "다수 용의자 반자동 총기 소지",
        "可能携带半自动枪械": "반자동 총기 소지 가능성",
        "疑似携带半自动枪械": "반자동 총기 소지 의심",
        "确认携带半自动枪械": "반자동 총기 소지 확인",
        "已确认携带半自动枪械": "반자동 총기 소지 확인",
        "突击步枪": "돌격소총",
        "携带突击步枪": "돌격소총 소지",
        "持有突击步枪": "돌격소총 소지",
        "持突击步枪": "돌격소총 소지",
        "嫌犯携带突击步枪": "용의자 돌격소총 소지",
        "嫌犯持有突击步枪": "용의자 돌격소총 소지",
        "多名嫌犯携带突击步枪": "다수 용의자 돌격소총 소지",
        "多名嫌犯持有突击步枪": "다수 용의자 돌격소총 소지",
        "可能携带突击步枪": "돌격소총 소지 가능성",
        "疑似携带突击步枪": "돌격소총 소지 의심",
        "确认携带突击步枪": "돌격소총 소지 확인",
        "已确认携带突击步枪": "돌격소총 소지 확인",
        "霰弹枪": "산탄총",
        "携带霰弹枪": "산탄총 소지",
        "持有霰弹枪": "산탄총 소지",
        "持霰弹枪": "산탄총 소지",
        "嫌犯携带霰弹枪": "용의자 산탄총 소지",
        "嫌犯持有霰弹枪": "용의자 산탄총 소지",
        "多名嫌犯携带霰弹枪": "다수 용의자 산탄총 소지",
        "多名嫌犯持有霰弹枪": "다수 용의자 산탄총 소지",
        "可能携带霰弹枪": "산탄총 소지 가능성",
        "疑似携带霰弹枪": "산탄총 소지 의심",
        "确认携带霰弹枪": "산탄총 소지 확인",
        "已确认携带霰弹枪": "산탄총 소지 확인",
        "冲锋枪": "기관단총",
        "携带冲锋枪": "기관단총 소지",
        "持有冲锋枪": "기관단총 소지",
        "持冲锋枪": "기관단총 소지",
        "嫌犯携带冲锋枪": "용의자 기관단총 소지",
        "嫌犯持有冲锋枪": "용의자 기관단총 소지",
        "多名嫌犯携带冲锋枪": "다수 용의자 기관단총 소지",
        "多名嫌犯持有冲锋枪": "다수 용의자 기관단총 소지",
        "可能携带冲锋枪": "기관단총 소지 가능성",
        "疑似携带冲锋枪": "기관단총 소지 의심",
        "确认携带冲锋枪": "기관단총 소지 확인",
        "已确认携带冲锋枪": "기관단총 소지 확인",
        "各单位正在请求空中支援": "전 병력 공중 지원 요청 중",
        "正在请求空中支援": "공중 지원 요청 중",
        "requesting air support": "공중 지원 요청 중",
        "roadblock deployment in progress": "도로 차단 설치 중"
    },
    "clothing": {
        "七分褲": "7부 바지",
        "上衣不明": "상의 미확인",
        "吊帶裙": "선드레스",
        "四角內褲": "트렁크 팬티",
        "夾克衫": "재킷",
        "奇諾褲": "치노 바지",
        "女襯衫": "블라우스",
        "工裝連體服": "작업복",
        "帽子不明": "모자 미확인",
        "慢跑褲": "조거 팬츠",
        "抓絨上衣": "플리스 상의",
        "搖粒絨上衣": "플리스",
        "摩托車夾克": "바이커 재킷",
        "摩托車背心": "바이커 조끼",
        "服装不明": "복장 미확인",
        "服裝不明": "복장 미확인",
        "未戴帽子": "모자 미착용",
        "未穿上衣": "상의 미착용",
        "束腳運動褲": "조거 팬츠",
        "格子襯衫": "체크 셔츠",
        "條紋衣物": "줄무늬 옷",
        "條紋襯衫": "줄무늬 셔츠",
        "機車馬甲": "바이커 조끼",
        "毛線帽": "비니",
        "沒有戴帽子": "모자 미착용",
        "沒有穿鞋": "신발 미착용",
        "沙灘短褲": "보드 쇼츠",
        "没有戴帽子": "모자 미착용",
        "没有穿鞋": "신발 미착용",
        "消防夾克": "소방복 상의",
        "游泳短褲": "수영 반바지",
        "無袖襯衫": "민소매 셔츠",
        "牛仔夾克": "데님 재킷",
        "田徑短褲": "육상용 반바지",
        "發帶": "머리띠",
        "皮夾克": "가죽 재킷",
        "短袖襯衫": "반팔 셔츠",
        "細繩丁字褲": "G스트링",
        "緊身束衣": "코르셋",
        "翻領t恤": "폴로 셔츠",
        "衣服沾有血跡": "옷에 혈흔 있음",
        "衣服沾有血迹": "옷에 혈흔 있음",
        "衣服破损": "옷 손상됨",
        "衣服破損": "옷 손상됨",
        "衣着不明": "복장 미확인",
        "衣著不明": "복장 미확인",
        "裤子不明": "바지 미확인",
        "褲子不明": "바지 미확인",
        "褲襪": "타이츠",
        "西裝": "정장",
        "西裝上衣": "블레이저",
        "費多拉帽": "페도라",
        "赤脚": "맨발",
        "赤腳": "맨발",
        "赤裸上身": "상반신 노출",
        "連帽夾克": "후드 재킷",
        "連衣褲": "점프슈트",
        "運動長褲": "트레이닝 바지",
        "醫護工作褲": "의료용 근무복 바지",
        "針織開衫": "카디건",
        "長上衣": "튜닉",
        "長款上衣": "튜닉",
        "長袖襯衫": "긴팔 셔츠",
        "露臍裝": "크롭톱",
        "鞋": "신발",
        "飛行員夾克": "항공 점퍼",
        "騎士背心": "바이커 조끼",
        "高可見度背心": "고시인성 조끼",
        "高可視度背心": "고시인성 조끼",
        "破损": "손상됨",
        "破損": "손상됨",
        "机车夹克": "바이커 재킷",
        "機車夾克": "바이커 재킷",
        "骑士夹克": "바이커 재킷",
        "騎士夾克": "바이커 재킷",
        "摩托车夹克": "바이커 재킷",
        "机车背心": "바이커 조끼",
        "機車背心": "바이커 조끼",
        "骑士背心": "바이커 조끼",
        "摩托车背心": "바이커 조끼",
        "比基尼": "비키니",
        "西服外套": "블레이저",
        "便西": "블레이저",
        "西装上衣": "블레이저",
        "女式衬衫": "블라우스",
        "女式襯衫": "블라우스",
        "女衬衫": "블라우스",
        "飞行夹克": "항공 점퍼",
        "飛行夾克": "항공 점퍼",
        "飞行员夹克": "항공 점퍼",
        "胸罩": "브래지어",
        "文胸": "브래지어",
        "乳罩": "브래지어",
        "开衫": "카디건",
        "開衫": "카디건",
        "针织开衫": "카디건",
        "束腰": "코르셋",
        "紧身胸衣": "코르셋",
        "緊身胸衣": "코르셋",
        "紧身束衣": "코르셋",
        "圆领衫": "라운드넥 상의",
        "圓領衫": "라운드넥 상의",
        "圆领上衣": "라운드넥 상의",
        "露脐上衣": "크롭톱",
        "露臍上衣": "크롭톱",
        "短款上衣": "크롭톱",
        "正装衬衫": "와이셔츠",
        "正裝襯衫": "와이셔츠",
        "消防服上衣": "소방복 상의",
        "消防外套": "소방복 상의",
        "消防夹克": "소방복 상의",
        "钓鱼背心": "낚시 조끼",
        "釣魚背心": "낚시 조끼",
        "抓绒衣": "플리스",
        "抓絨衣": "플리스",
        "摇粒绒上衣": "플리스",
        "高可视度反光背心": "고시인성 조끼",
        "高可见度背心": "고시인성 조끼",
        "反光背心": "고시인성 조끼",
        "帽衫": "후드티",
        "连帽上衣": "후드티",
        "連帽上衣": "후드티",
        "救生衣": "구명조끼",
        "救生背心": "구명조끼",
        "睡衣上衣": "잠옷 상의",
        "睡衣上装": "잠옷 상의",
        "polo衫": "폴로 셔츠",
        "马球衫": "폴로 셔츠",
        "馬球衫": "폴로 셔츠",
        "翻领t恤": "폴로 셔츠",
        "雨衣": "우비",
        "长袍": "가운",
        "長袍": "가운",
        "浴袍": "가운",
        "披肩": "숄",
        "战术背心": "전술 조끼",
        "戰術背心": "전술 조끼",
        "无袖背心": "민소매",
        "無袖背心": "민소매",
        "风衣": "트렌치코트",
        "風衣": "트렌치코트",
        "束腰外衣": "튜닉",
        "长款上衣": "튜닉",
        "丁字裤": "끈 팬티",
        "丁字褲": "끈 팬티",
        "g弦裤": "G스트링",
        "g弦褲": "G스트링",
        "细绳丁字裤": "G스트링",
        "铅笔裙": "펜슬 스커트",
        "鉛筆裙": "펜슬 스커트",
        "冲浪短裤": "보드 쇼츠",
        "衝浪短褲": "보드 쇼츠",
        "沙滩短裤": "보드 쇼츠",
        "平角内裤": "트렁크 팬티",
        "平角內褲": "트렁크 팬티",
        "四角内裤": "트렁크 팬티",
        "三角内裤": "삼각팬티",
        "三角內褲": "삼각팬티",
        "工装短裤": "카고 반바지",
        "工裝短褲": "카고 반바지",
        "斜纹棉裤": "치노 바지",
        "斜紋棉褲": "치노 바지",
        "奇诺裤": "치노 바지",
        "束脚裤": "조거 팬츠",
        "束腳褲": "조거 팬츠",
        "慢跑裤": "조거 팬츠",
        "卡其长裤": "카키 바지",
        "卡其長褲": "카키 바지",
        "打底裤": "레깅스",
        "打底褲": "레깅스",
        "手术服": "의료복",
        "手術服": "의료복",
        "医护服": "의료복",
        "醫護服": "의료복",
        "泳裤": "수영 반바지",
        "泳褲": "수영 반바지",
        "游泳短裤": "수영 반바지",
        "连裤袜": "타이츠",
        "連褲襪": "타이츠",
        "运动短裤": "운동 반바지",
        "運動短褲": "운동 반바지",
        "内裤": "속옷",
        "內褲": "속옷",
        "内衣": "속옷",
        "內衣": "속옷",
        "紧身连体衣": "보디슈트",
        "緊身連體衣": "보디슈트",
        "束缚装": "본디지 슈트",
        "束縛裝": "본디지 슈트",
        "鸡尾酒礼服": "칵테일 드레스",
        "雞尾酒禮服": "칵테일 드레스",
        "戏服": "코스튬",
        "戲服": "코스튬",
        "装扮服": "코스튬",
        "裝扮服": "코스튬",
        "飞行服": "비행복",
        "飛行服": "비행복",
        "病号服": "환자복",
        "病號服": "환자복",
        "病服": "환자복",
        "迷你连衣裙": "미니 원피스",
        "迷你連衣裙": "미니 원피스",
        "睡裙": "잠옷 드레스",
        "连体短裤": "롬퍼",
        "連體短褲": "롬퍼",
        "潜水服": "잠수복",
        "潛水服": "잠수복",
        "太阳裙": "선드레스",
        "太陽裙": "선드레스",
        "吊带裙": "선드레스",
        "泳衣": "수영복",
        "游泳衣": "수영복",
        "泰迪内衣": "테디 란제리",
        "泰迪內衣": "테디 란제리",
        "裹身裙": "랩 드레스",
        "裹身连衣裙": "랩 드레스",
        "军帽": "군모",
        "軍帽": "군모",
        "自行车头盔": "자전거 헬멧",
        "自行車頭盔": "자전거 헬멧",
        "船形帽": "보트 햇",
        "船型帽": "보트 햇",
        "渔夫帽": "버킷햇",
        "漁夫帽": "버킷햇",
        "水桶帽": "버킷햇",
        "竞选帽": "캠페인 햇",
        "競選帽": "캠페인 햇",
        "牛仔帽": "카우보이 모자",
        "潜水面罩": "잠수 마스크",
        "潛水面罩": "잠수 마스크",
        "软呢礼帽": "페도라",
        "軟呢禮帽": "페도라",
        "费多拉帽": "페도라",
        "消防头盔": "소방 헬멧",
        "消防頭盔": "소방 헬멧",
        "橄榄球头盔": "미식축구 헬멧",
        "橄欖球頭盔": "미식축구 헬멧",
        "头带": "머리띠",
        "頭帶": "머리띠",
        "发带": "머리띠",
        "髮帶": "머리띠",
        "化装舞会面具": "가면무도회 가면",
        "化裝舞會面具": "가면무도회 가면",
        "摩托车头盔": "오토바이 헬멧",
        "摩托車頭盔": "오토바이 헬멧",
        "搞怪帽": "장난감 모자",
        "趣味帽": "장난감 모자",
        "搞怪面具": "장난감 가면",
        "趣味面具": "장난감 가면",
        "海盗帽": "해적 모자",
        "海盜帽": "해적 모자",
        "防毒面具": "방독면",
        "浴帽": "샤워 캡",
        "医用口罩": "수술용 마스크",
        "醫用口罩": "수술용 마스크",
        "外科口罩": "수술용 마스크",
        "高顶礼帽": "실크해트",
        "高頂禮帽": "실크해트",
        "遮阳帽": "선바이저",
        "遮陽帽": "선바이저",
        "空顶帽": "선바이저",
        "a bandana": "반다나",
        "bandana": "반다나",
        "a baseball cap": "야구 모자",
        "baseball cap": "야구 모자",
        "a baseball hat": "야구 모자",
        "baseball hat": "야구 모자",
        "a beanie": "비니",
        "beanie": "비니",
        "a bicycle helmet": "자전거 헬멧",
        "bicycle helmet": "자전거 헬멧",
        "a boat hat": "보트 햇",
        "boat hat": "보트 햇",
        "a bucket hat": "버킷햇",
        "bucket hat": "버킷햇",
        "a campaign hat": "캠페인 햇",
        "campaign hat": "캠페인 햇",
        "a cowboy hat": "카우보이 모자",
        "cowboy hat": "카우보이 모자",
        "a diving mask": "잠수 마스크",
        "diving mask": "잠수 마스크",
        "a fedora": "페도라",
        "fedora": "페도라",
        "a firefighter helmet": "소방 헬멧",
        "firefighter helmet": "소방 헬멧",
        "a football helmet": "미식축구 헬멧",
        "football helmet": "미식축구 헬멧",
        "a hat": "모자",
        "hat": "모자",
        "a headband": "머리띠",
        "headband": "머리띠",
        "a helmet": "헬멧",
        "helmet": "헬멧",
        "a mask": "마스크",
        "mask": "마스크",
        "a masquerade mask": "가면무도회 가면",
        "masquerade mask": "가면무도회 가면",
        "a motorcycle helmet": "오토바이 헬멧",
        "motorcycle helmet": "오토바이 헬멧",
        "a novelty hat": "장난감 모자",
        "novelty hat": "장난감 모자",
        "a novelty mask": "장난감 가면",
        "novelty mask": "장난감 가면",
        "a pirate hat": "해적 모자",
        "pirate hat": "해적 모자",
        "a respirator": "방독면",
        "respirator": "방독면",
        "a shower cap": "샤워 캡",
        "shower cap": "샤워 캡",
        "a surgical mask": "수술용 마스크",
        "surgical mask": "수술용 마스크",
        "a tophat": "실크해트",
        "tophat": "실크해트",
        "a visor": "선바이저",
        "visor": "선바이저",
        "an army cap": "군모",
        "army cap": "군모",
        "a g-string": "G스트링",
        "g-string": "G스트링",
        "a pencil skirt": "펜슬 스커트",
        "pencil skirt": "펜슬 스커트",
        "a thong": "끈 팬티",
        "thong": "끈 팬티",
        "board shorts": "보드 쇼츠",
        "boxers": "트렁크 팬티",
        "briefs": "삼각팬티",
        "cargo pants": "카고 바지",
        "cargo shorts": "카고 반바지",
        "chinos": "치노 바지",
        "dress pants": "정장 바지",
        "jeans": "청바지",
        "joggers": "조거 팬츠",
        "khakis": "카키 바지",
        "leggings": "레깅스",
        "pants": "바지",
        "scrubs": "의료복",
        "shorts": "반바지",
        "skirt": "치마",
        "sweatpants": "트레이닝 바지",
        "swimming shorts": "수영 반바지",
        "tights": "타이츠",
        "track shorts": "운동 반바지",
        "underwear": "속옷",
        "bodysuit": "보디슈트",
        "bondage suit": "본디지 슈트",
        "cocktail dress": "칵테일 드레스",
        "costume": "코스튬",
        "dress": "원피스",
        "flightsuit": "비행복",
        "hospital gown": "환자복",
        "jumpsuit": "점프슈트",
        "mini dress": "미니 원피스",
        "nightgown": "잠옷 드레스",
        "romper": "롬퍼",
        "scuba suit": "잠수복",
        "sundress": "선드레스",
        "swimsuit": "수영복",
        "teddy": "테디 란제리",
        "uniform": "제복",
        "wrap dress": "랩 드레스",
        "biker jacket": "바이커 재킷",
        "biker vest": "바이커 조끼",
        "bikini": "비키니",
        "blazer": "블레이저",
        "blouse": "블라우스",
        "bomber jacket": "항공 점퍼",
        "bra": "브래지어",
        "cardigan": "카디건",
        "coat": "코트",
        "corset": "코르셋",
        "crewneck": "라운드넥 상의",
        "crop top": "크롭톱",
        "denim jacket": "데님 재킷",
        "dress shirt": "와이셔츠",
        "firefighter coat": "소방복 상의",
        "fishing vest": "낚시 조끼",
        "fleece": "플리스",
        "hivis vest": "고시인성 조끼",
        "hoodie": "후드티",
        "jacket": "재킷",
        "life vest": "구명조끼",
        "pajama top": "잠옷 상의",
        "polo": "폴로 셔츠",
        "rain coat": "우비",
        "robe": "가운",
        "shawl": "숄",
        "shirt": "셔츠",
        "sweatshirt": "맨투맨",
        "tactical vest": "전술 조끼",
        "tanktop": "민소매",
        "top": "상의",
        "trenchcoat": "트렌치코트",
        "tshirt": "티셔츠",
        "tunic": "튜닉",
        "vest": "조끼",
        "高可視度反光背心": "고시인성 반사 조끼",
        "睡衣上裝": "잠옷 상의",
        "连体短裤装": "롬퍼",
        "連體短褲裝": "롬퍼",
        "扮装服": "코스튬",
        "扮裝服": "코스튬",
        "裹身連衣裙": "랩 원피스",
        "夏日连衣裙": "여름 원피스",
        "夏日連衣裙": "여름 원피스",
        "细带丁字裤": "끈 티팬티",
        "細帶丁字褲": "끈 티팬티",
        "空頂帽": "선캡",
        "消防服外套": "소방복 상의",
        "圓領上衣": "라운드넥 상의",
        "钓鱼马甲": "낚시 조끼",
        "釣魚馬甲": "낚시 조끼",
        "馬甲": "조끼",
        "连体内衣": "테디",
        "連體內衣": "테디",
        "抓绒上衣": "플리스 상의",
        "机车马甲": "바이커 조끼",
        "束身衣": "코르셋",
        "袍子": "로브",
        "长上衣": "튜닉",
        "露脐装": "크롭톱",
        "七分裤": "7부 바지",
        "医护工作裤": "의료용 근무복 바지",
        "半身裙": "스커트",
        "比基尼上衣": "비키니 상의",
        "高可视度背心": "고시인성 조끼",
        "亮灰色": "밝은 회색",
        "连帽衫": "후드티",
        "田径短裤": "육상용 반바지",
        "裤袜": "타이츠",
        "连衣裤": "점프슈트",
        "运动裤": "트레이닝 바지",
        "运动长裤": "트레이닝 바지",
        "束脚运动裤": "조거 팬츠",
        "条纹衣物": "줄무늬 옷"
    },
    "color": {
        "五顏六色": "여러 색상의",
        "亮紅色": "밝은 빨간색",
        "亮綠色": "밝은 초록색",
        "亮黃色": "밝은 노란색",
        "双色": "투톤",
        "圖形印花": "그래픽이 있는",
        "帶品牌標誌": "브랜드 로고가 있는",
        "帶幫派標誌": "갱단 표식이 있는",
        "帶幫派標識": "갱단 표식이 있는",
        "深銀色": "짙은 은색",
        "淺色的": "옅은 색상의",
        "灰黃兩色": "회색과 노란색의",
        "灰黃雙色": "회색과 노란색의",
        "無色": "무색",
        "粉紅色": "분홍색",
        "色彩鮮艷": "밝은 색상의",
        "透明": "투명",
        "雙色": "투톤",
        "雜灰色": "회색 혼방",
        "顏色不明": "색상 미확인",
        "顏色未知": "색상 미확인",
        "顏色鮮艷": "밝은 색상의",
        "颜色不明": "색상 미확인",
        "颜色未知": "색상 미확인",
        "鮮艷": "밝은 색상의",
        "鮮艷的": "밝은 색상의",
        "漂白水洗": "탈색된",
        "漂白洗水": "탈색된",
        "漂白": "탈색된",
        "品牌标识": "브랜드 로고가 있는",
        "品牌標識": "브랜드 로고가 있는",
        "带品牌标志": "브랜드 로고가 있는",
        "品牌": "브랜드 로고가 있는",
        "鲜艳": "밝은 색상의",
        "鮮豔": "밝은 색상의",
        "鲜艳的": "밝은 색상의",
        "颜色鲜艳": "밝은 색상의",
        "色彩鲜艳": "밝은 색상의",
        "深色": "어두운 색상의",
        "深色的": "어두운 색상의",
        "暗色": "어두운 색상의",
        "浅色": "옅은 색상의",
        "淺色": "옅은 색상의",
        "浅色的": "옅은 색상의",
        "做旧": "빈티지 가공된",
        "做舊": "빈티지 가공된",
        "破旧": "빈티지 가공된",
        "破舊": "빈티지 가공된",
        "帮派标识": "갱단 표식이 있는",
        "幫派標識": "갱단 표식이 있는",
        "带帮派标识": "갱단 표식이 있는",
        "带帮派标志": "갱단 표식이 있는",
        "图案": "그래픽이 있는",
        "圖案": "그래픽이 있는",
        "印花": "그래픽이 있는",
        "图形印花": "그래픽이 있는",
        "有图案": "무늬가 있는",
        "有圖案": "무늬가 있는",
        "花纹": "무늬가 있는",
        "花紋": "무늬가 있는",
        "多色": "여러 색상의",
        "多彩": "여러 색상의",
        "五颜六色": "여러 색상의",
        "石洗": "스톤워싱된",
        "石磨水洗": "스톤워싱된",
        "条纹": "줄무늬",
        "條紋": "줄무늬",
        "酸洗": "애시드 워싱된",
        "格纹": "체크 무늬",
        "格紋": "체크 무늬",
        "格子": "체크 무늬",
        "藏青色": "남색",
        "藏蓝色": "남색",
        "藏藍色": "남색",
        "深灰": "짙은 회색",
        "深藍": "짙은 파란색",
        "深蓝": "짙은 파란색",
        "深红": "짙은 빨간색",
        "深紅": "짙은 빨간색",
        "a beige": "베이지색",
        "beige": "베이지색",
        "a black": "검은색",
        "black": "검은색",
        "a bleach wash": "탈색된",
        "bleach wash": "탈색된",
        "a blue": "파란색",
        "blue": "파란색",
        "a branded": "브랜드 로고가 있는",
        "branded": "브랜드 로고가 있는",
        "a bright green": "밝은 초록색",
        "bright green": "밝은 초록색",
        "a bright orange": "밝은 주황색",
        "bright orange": "밝은 주황색",
        "a bright red": "밝은 빨간색",
        "bright red": "밝은 빨간색",
        "a bright yellow": "밝은 노란색",
        "bright yellow": "밝은 노란색",
        "a brightly colored": "밝은 색상의",
        "brightly colored": "밝은 색상의",
        "a brown": "갈색",
        "brown": "갈색",
        "a dark blue": "짙은 파란색",
        "dark blue": "짙은 파란색",
        "a dark colored": "어두운 색상의",
        "dark colored": "어두운 색상의",
        "a dark grey": "짙은 회색",
        "dark grey": "짙은 회색",
        "a dark orange": "짙은 주황색",
        "dark orange": "짙은 주황색",
        "a dark red": "짙은 빨간색",
        "dark red": "짙은 빨간색",
        "a dark silver": "짙은 은색",
        "dark silver": "짙은 은색",
        "a distressed": "빈티지 가공된",
        "distressed": "빈티지 가공된",
        "a gang affiliated": "갱단 표식이 있는",
        "gang affiliated": "갱단 표식이 있는",
        "a gold": "금색",
        "gold": "금색",
        "a graphic": "그래픽이 있는",
        "graphic": "그래픽이 있는",
        "a green": "초록색",
        "green": "초록색",
        "a grey": "회색",
        "grey": "회색",
        "a heather grey": "멜란지 회색",
        "heather grey": "멜란지 회색",
        "a khaki": "카키색",
        "khaki": "카키색",
        "a light blue": "하늘색",
        "light blue": "하늘색",
        "a light colored": "옅은 색상의",
        "light colored": "옅은 색상의",
        "a light grey": "연한 회색",
        "light grey": "연한 회색",
        "a multi-colored": "여러 색상의",
        "multi-colored": "여러 색상의",
        "a patterned": "무늬가 있는",
        "patterned": "무늬가 있는",
        "a pink": "분홍색",
        "pink": "분홍색",
        "a purple": "보라색",
        "purple": "보라색",
        "a red": "빨간색",
        "red": "빨간색",
        "a silver": "은색",
        "silver": "은색",
        "a stone wash": "스톤워싱된",
        "stone wash": "스톤워싱된",
        "a striped": "줄무늬",
        "striped": "줄무늬",
        "a white": "흰색",
        "white": "흰색",
        "a yellow": "노란색",
        "yellow": "노란색",
        "an acid wash": "애시드 워싱된",
        "acid wash": "애시드 워싱된",
        "an orange": "주황색",
        "orange": "주황색",
        "a wrapped": "랩핑된",
        "wrapped": "랩핑된",
        "带品牌标识": "브랜드 로고가 있는",
        "帶品牌標識": "브랜드 로고가 있는",
        "亮灰色": "밝은 회색",
        "带图案": "무늬가 있는",
        "帶圖案": "무늬가 있는",
        "带有帮派标识": "갱단 표식이 있는",
        "帶有幫派標識": "갱단 표식이 있는",
        "彩色": "다색",
        "杂灰色": "회색 혼방",
        "灰黄两色": "회색과 노란색의",
        "灰黄双色": "회색과 노란색의"
    },
    "appearance": {
        "20多歲的亞裔女性": "아시아계 여성 · 20대",
        "20多歲的亞裔男性": "아시아계 남성 · 20대",
        "20多歲的人，體型中等": "보통 체격 · 20대",
        "20多歲的人，體型健壯": "건장한 체형 · 20대",
        "20多歲的人，體型瘦小": "작은 체격 · 20대",
        "20多歲的人，體型肌肉型": "근육질 · 20대",
        "20多歲的人，體型肥胖": "비만 체형 · 20대",
        "20多歲的人，體型苗條": "마른 체형 · 20대",
        "20多歲的人，體型較壯碩": "큰 체격 · 20대",
        "20多歲的人，體型魁梧": "큰 체격 · 20대",
        "20多歲的女性，體型健壯": "여성 · 건장한 체형 · 20대",
        "20多歲的女性，體型瘦小": "여성 · 작은 체격 · 20대",
        "20多歲的拉丁裔女性": "라틴계 여성 · 20대",
        "20多歲的拉丁裔男性": "라틴계 남성 · 20대",
        "20多歲的混血女性": "혼혈 여성 · 20대",
        "20多歲的混血男性": "혼혈 남성 · 20대",
        "20多歲的男性，體型瘦小": "남성 · 작은 체격 · 20대",
        "20多歲的白人女性": "백인 여성 · 20대",
        "20多歲的白人男性": "백인 남성 · 20대",
        "20多歲的黑人女性": "흑인 여성 · 20대",
        "20多歲的黑人男性": "흑인 남성 · 20대",
        "30多歲的亞裔女性": "아시아계 여성 · 30대",
        "30多歲的亞裔男性": "아시아계 남성 · 30대",
        "30多歲的人，體型中等": "보통 체격 · 30대",
        "30多歲的人，體型健壯": "건장한 체형 · 30대",
        "30多歲的人，體型瘦小": "작은 체격 · 30대",
        "30多歲的人，體型肌肉型": "근육질 · 30대",
        "30多歲的人，體型肥胖": "비만 체형 · 30대",
        "30多歲的人，體型苗條": "마른 체형 · 30대",
        "30多歲的人，體型較壯碩": "큰 체격 · 30대",
        "30多歲的人，體型魁梧": "큰 체격 · 30대",
        "30多歲的女性，體型瘦小": "여성 · 작은 체격 · 30대",
        "30多歲的拉丁裔女性": "라틴계 여성 · 30대",
        "30多歲的拉丁裔男性": "라틴계 남성 · 30대",
        "30多歲的混血女性": "혼혈 여성 · 30대",
        "30多歲的混血男性": "혼혈 남성 · 30대",
        "30多歲的白人女性": "백인 여성 · 30대",
        "30多歲的白人男性": "백인 남성 · 30대",
        "30多歲的黑人女性": "흑인 여성 · 30대",
        "30多歲的黑人男性": "흑인 남성 · 30대",
        "40多歲的亞裔女性": "아시아계 여성 · 40대",
        "40多歲的亞裔男性": "아시아계 남성 · 40대",
        "40多歲的人，體型中等": "보통 체격 · 40대",
        "40多歲的人，體型健壯": "건장한 체형 · 40대",
        "40多歲的人，體型瘦小": "작은 체격 · 40대",
        "40多歲的人，體型肌肉型": "근육질 · 40대",
        "40多歲的人，體型肥胖": "비만 체형 · 40대",
        "40多歲的人，體型苗條": "마른 체형 · 40대",
        "40多歲的人，體型較壯碩": "큰 체격 · 40대",
        "40多歲的人，體型魁梧": "큰 체격 · 40대",
        "40多歲的拉丁裔女性": "라틴계 여성 · 40대",
        "40多歲的拉丁裔男性": "라틴계 남성 · 40대",
        "40多歲的混血女性": "혼혈 여성 · 40대",
        "40多歲的混血男性": "혼혈 남성 · 40대",
        "40多歲的白人女性": "백인 여성 · 40대",
        "40多歲的白人男性": "백인 남성 · 40대",
        "40多歲的黑人女性": "흑인 여성 · 40대",
        "40多歲的黑人男性": "흑인 남성 · 40대",
        "50多歲的亞裔女性": "아시아계 여성 · 50대",
        "50多歲的亞裔男性": "아시아계 남성 · 50대",
        "50多歲的人，體型中等": "보통 체격 · 50대",
        "50多歲的人，體型健壯": "건장한 체형 · 50대",
        "50多歲的人，體型瘦小": "작은 체격 · 50대",
        "50多歲的人，體型肌肉型": "근육질 · 50대",
        "50多歲的人，體型肥胖": "비만 체형 · 50대",
        "50多歲的人，體型苗條": "마른 체형 · 50대",
        "50多歲的人，體型較壯碩": "큰 체격 · 50대",
        "50多歲的人，體型魁梧": "큰 체격 · 50대",
        "50多歲的拉丁裔女性": "라틴계 여성 · 50대",
        "50多歲的拉丁裔男性": "라틴계 남성 · 50대",
        "50多歲的混血女性": "혼혈 여성 · 50대",
        "50多歲的混血男性": "혼혈 남성 · 50대",
        "50多歲的白人女性": "백인 여성 · 50대",
        "50多歲的白人男性": "백인 남성 · 50대",
        "50多歲的黑人女性": "흑인 여성 · 50대",
        "50多歲的黑人男性": "흑인 남성 · 50대",
        "60多歲的亞裔女性": "아시아계 여성 · 60대",
        "60多歲的亞裔男性": "아시아계 남성 · 60대",
        "60多歲的人，體型中等": "보통 체격 · 60대",
        "60多歲的人，體型健壯": "건장한 체형 · 60대",
        "60多歲的人，體型瘦小": "작은 체격 · 60대",
        "60多歲的人，體型肌肉型": "근육질 · 60대",
        "60多歲的人，體型肥胖": "비만 체형 · 60대",
        "60多歲的人，體型苗條": "마른 체형 · 60대",
        "60多歲的人，體型較壯碩": "큰 체격 · 60대",
        "60多歲的人，體型魁梧": "큰 체격 · 60대",
        "60多歲的女性，體型較壯碩": "여성 · 큰 체격 · 60대",
        "60多歲的拉丁裔女性": "라틴계 여성 · 60대",
        "60多歲的拉丁裔男性": "라틴계 남성 · 60대",
        "60多歲的混血女性": "혼혈 여성 · 60대",
        "60多歲的混血男性": "혼혈 남성 · 60대",
        "60多歲的白人女性": "백인 여성 · 60대",
        "60多歲的白人男性": "백인 남성 · 60대",
        "60多歲的黑人女性": "흑인 여성 · 60대",
        "60多歲的黑人男性": "흑인 남성 · 60대",
        "一名中年女性，體型中等": "여성 · 보통 체격 · 중년",
        "一名體型較壯碩的亞裔男性": "아시아계 남성 · 큰 체격",
        "一名體型較壯碩的白人男性": "백인 남성 · 큰 체격",
        "一名體型較壯碩的黑人女性": "흑인 여성 · 큰 체격",
        "一名體格健壯的拉丁裔女性": "라틴계 여성 · 건장한 체형",
        "中年女性": "중년 여성",
        "中年男性": "중년 남성",
        "中年男性，體型較壯碩": "남성 · 큰 체격 · 중년",
        "中年的人，體型中等": "보통 체격 · 중년",
        "中年的人，體型瘦小": "작은 체격 · 중년",
        "中年的人，體型較壯碩": "큰 체격 · 중년",
        "中年的人，體型魁梧": "큰 체격 · 중년",
        "中等亞裔女性": "아시아계 여성 · 보통 체격",
        "中等亞裔男性": "아시아계 남성 · 보통 체격",
        "中等體型的亞裔男性": "아시아계 남성 · 보통 체격",
        "亞裔女性，體型瘦小": "아시아계 여성 · 작은 체격",
        "亞裔男性，體型瘦小": "아시아계 남성 · 작은 체격",
        "体型不明": "체형 미확인",
        "健美體型": "운동으로 다져진 체형",
        "光頭": "대머리",
        "剃光頭": "삭발",
        "壯實": "건장한 체형",
        "女性，40多歲，體型瘦小": "여성 · 작은 체격 · 40대",
        "女性，60多歲，體型瘦小": "여성 · 작은 체격 · 60대",
        "女性，中年，體型瘦小": "여성 · 작은 체격 · 중년",
        "女性，年輕，體型瘦小": "여성 · 작은 체격 · 젊은 나이",
        "女性，年長，體型瘦小": "여성 · 작은 체격 · 고령",
        "年輕女性": "젊은 여성",
        "年輕女性，體型較壯碩": "여성 · 큰 체격 · 젊은 나이",
        "年輕男性": "젊은 남성",
        "年輕男性，體格較壯碩": "남성 · 큰 체격 · 젊은 나이",
        "年輕的人，體型中等": "보통 체격 · 젊은 나이",
        "年輕的人，體型瘦小": "작은 체격 · 젊은 나이",
        "年輕的人，體型較壯碩": "큰 체격 · 젊은 나이",
        "年輕的人，體型魁梧": "큰 체격 · 젊은 나이",
        "年轻女性": "젊은 여성",
        "年轻男性": "젊은 남성",
        "年長的人，體型中等": "보통 체격 · 고령",
        "年長的人，體型瘦小": "작은 체격 · 고령",
        "年長的人，體型較壯碩": "큰 체격 · 고령",
        "年長的人，體型魁梧": "큰 체격 · 고령",
        "年齡不明": "연령 미확인",
        "年龄不明": "연령 미확인",
        "性別不明": "성별 미확인",
        "性别不明": "성별 미확인",
        "成年女性": "성인 여성",
        "成年男性": "성인 남성",
        "戴着墨镜": "선글라스 착용",
        "戴着眼镜": "안경 착용",
        "戴著墨鏡": "선글라스 착용",
        "戴著眼鏡": "안경 착용",
        "手臂有紋身": "팔에 문신 있음",
        "手臂有纹身": "팔에 문신 있음",
        "手臂紋身": "팔에 문신",
        "扎着马尾": "포니테일",
        "扎著馬尾": "포니테일",
        "拉丁裔女性，體型瘦小": "라틴계 여성 · 작은 체격",
        "拉丁裔男性，體型瘦小": "라틴계 남성 · 작은 체격",
        "有紋身": "문신 있음",
        "棕發": "갈색 머리",
        "棕色頭髮": "갈색 머리",
        "波浪發": "웨이브 머리",
        "混血女性，體型瘦小": "혼혈 여성 · 작은 체격",
        "混血男性，體型瘦小": "혼혈 남성 · 작은 체격",
        "灰白頭髮": "회색 머리",
        "男性，中年，體型瘦小": "남성 · 작은 체격 · 중년",
        "男性，年輕，體型瘦小": "남성 · 작은 체격 · 젊은 나이",
        "男性，年長，體型瘦小": "남성 · 작은 체격 · 고령",
        "留着短发": "짧은 머리",
        "留着络腮胡": "턱수염 있음",
        "留着长发": "긴 머리",
        "留著短發": "짧은 머리",
        "留著絡腮胡": "턱수염 있음",
        "留著長髮": "긴 머리",
        "瘦小亞裔女性": "아시아계 여성 · 작은 체격",
        "瘦小亞裔男性": "아시아계 남성 · 작은 체격",
        "白人女性，體型瘦小": "백인 여성 · 작은 체격",
        "白人男性，體型瘦小": "백인 남성 · 작은 체격",
        "白發": "흰 머리",
        "直發": "곧은 머리",
        "短發": "짧은 머리",
        "矮個子": "키가 작음",
        "禿頭": "대머리",
        "种族不明": "인종 미확인",
        "種族不明": "인종 미확인",
        "紅色頭髮": "붉은 머리",
        "紅髮": "붉은 머리",
        "老年女性": "노년 여성",
        "老年男性": "노년 남성",
        "肌肉發達": "근육질",
        "脸上有疤痕": "얼굴에 흉터 있음",
        "臉上有疤痕": "얼굴에 흉터 있음",
        "身高不明": "신장 미확인",
        "較壯碩亞裔女性": "아시아계 여성 · 큰 체격",
        "較壯碩亞裔男性": "아시아계 남성 · 큰 체격",
        "較壯碩拉丁裔女性": "라틴계 여성 · 큰 체격",
        "較壯碩拉丁裔男性": "라틴계 남성 · 큰 체격",
        "較壯碩混血女性": "혼혈 여성 · 큰 체격",
        "較壯碩混血男性": "혼혈 남성 · 큰 체격",
        "較壯碩白人女性": "백인 여성 · 큰 체격",
        "較壯碩白人男性": "백인 남성 · 큰 체격",
        "較壯碩黑人女性": "흑인 여성 · 큰 체격",
        "較壯碩黑人男性": "흑인 남성 · 큰 체격",
        "運動員體型": "운동으로 다져진 체형",
        "金色頭髮": "금발",
        "面部有疤痕": "얼굴에 흉터 있음",
        "頸部有紋身": "목에 문신 있음",
        "頸部紋身": "목에 문신",
        "颈部有纹身": "목에 문신 있음",
        "馬尾": "포니테일",
        "體型不明": "체형 미확인",
        "體型瘦小": "작은 체격",
        "體型瘦小的白人男性": "백인 남성 · 작은 체격",
        "體型瘦小的黑人男性": "흑인 남성 · 작은 체격",
        "體型較壯碩的拉丁裔男性": "라틴계 남성 · 큰 체격",
        "體型較壯碩的混血女性": "혼혈 여성 · 큰 체격",
        "體型較壯碩的黑人男性": "흑인 남성 · 큰 체격",
        "體型較大": "큰 체격",
        "體型較小": "작은 체격",
        "體格較大": "큰 체격",
        "體格較小": "작은 체격",
        "高個": "키가 큼",
        "高個子": "키가 큼",
        "高個子女性": "키 큰 여성",
        "高個子男性": "키 큰 남성",
        "高個男子": "키 큰 남성",
        "鬍子": "수염",
        "魁梧亞裔女性": "아시아계 여성 · 큰 체격",
        "魁梧亞裔男性": "아시아계 남성 · 큰 체격",
        "黑人女性，體型瘦小": "흑인 여성 · 작은 체격",
        "黑人男性，體型瘦小": "흑인 남성 · 작은 체격",
        "黑色頭髮": "검은 머리",
        "身材健壮的白人男性": "백인 남성 · 건장한 체형",
        "身材健壯的白人男性": "백인 남성 · 건장한 체형",
        "黑发女性": "검은 머리 여성",
        "黑髮女性": "검은 머리 여성",
        "留着胡须": "수염 있음",
        "留著鬍鬚": "수염 있음",
        "留著胡鬚": "수염 있음",
        "运动型": "운동으로 다져진 체형",
        "運動型": "운동으로 다져진 체형",
        "运动员体型": "운동으로 다져진 체형",
        "健美体型": "운동으로 다져진 체형",
        "较大体型": "큰 체격",
        "較大體型": "큰 체격",
        "体型较大": "큰 체격",
        "体格较大": "큰 체격",
        "大块头": "큰 체격",
        "大塊頭": "큰 체격",
        "体型中等": "보통 체형",
        "體型中等": "보통 체형",
        "中等身材": "보통 체형",
        "中等体格": "보통 체형",
        "中等體格": "보통 체형",
        "小体型": "작은 체격",
        "小體型": "작은 체격",
        "体型较小": "작은 체격",
        "体格较小": "작은 체격",
        "娇小": "작은 체격",
        "嬌小": "작은 체격",
        "苗条": "마른 체형",
        "苗條": "마른 체형",
        "纤瘦": "마른 체형",
        "纖瘦": "마른 체형",
        "瘦弱": "마른 체형",
        "肌肉型": "근육질",
        "肌肉结实": "근육질",
        "肌肉結實": "근육질",
        "壮硕": "건장한 체형",
        "壯碩": "건장한 체형",
        "结实": "건장한 체형",
        "結實": "건장한 체형",
        "老年": "고령",
        "年迈": "고령",
        "年邁": "고령",
        "上年纪": "고령",
        "上年紀": "고령",
        "中年": "중년",
        "年轻": "젊은 사람",
        "年輕": "젊은 사람",
        "亚裔男性": "아시아계 남성",
        "亞裔男性": "아시아계 남성",
        "亚洲男性": "아시아계 남성",
        "亞洲男性": "아시아계 남성",
        "亚裔女性": "아시아계 여성",
        "亞裔女性": "아시아계 여성",
        "亚洲女性": "아시아계 여성",
        "亞洲女性": "아시아계 여성",
        "黑人男性": "흑인 남성",
        "黑人男子": "흑인 남성",
        "黑人女性": "흑인 여성",
        "黑人女子": "흑인 여성",
        "白人男性": "백인 남성",
        "白人男子": "백인 남성",
        "高加索男性": "백인 남성",
        "白人女性": "백인 여성",
        "白人女子": "백인 여성",
        "高加索女性": "백인 여성",
        "拉丁裔男性": "라틴계 남성",
        "拉美裔男性": "라틴계 남성",
        "拉丁裔女性": "라틴계 여성",
        "拉美裔女性": "라틴계 여성",
        "混血男性": "혼혈 남성",
        "混血男子": "혼혈 남성",
        "混血女性": "혼혈 여성",
        "混血女子": "혼혈 여성",
        "蓝眼睛": "파란 눈",
        "藍眼睛": "파란 눈",
        "棕色眼睛": "갈색 눈",
        "绿色眼睛": "초록색 눈",
        "綠色眼睛": "초록색 눈",
        "体型较壮硕": "큰 체격",
        "體型較壯碩": "큰 체격",
        "较壮硕": "큰 체격",
        "較壯碩": "큰 체격",
        "体型肌肉型": "근육질",
        "體型肌肉型": "근육질",
        "体型苗条": "마른 체형",
        "體型苗條": "마른 체형",
        "a black female": "흑인 여성",
        "black female": "흑인 여성",
        "a black male": "흑인 남성",
        "black male": "흑인 남성",
        "a caucasian female": "백인 여성",
        "caucasian female": "백인 여성",
        "a caucasian male": "백인 남성",
        "caucasian male": "백인 남성",
        "a latina female": "라틴계 여성",
        "latina female": "라틴계 여성",
        "a latino male": "라틴계 남성",
        "latino male": "라틴계 남성",
        "a mixed ethnicity female": "혼혈 여성",
        "mixed ethnicity female": "혼혈 여성",
        "a mixed ethnicity male": "혼혈 남성",
        "mixed ethnicity male": "혼혈 남성",
        "an asian female": "아시아계 여성",
        "asian female": "아시아계 여성",
        "an asian male": "아시아계 남성",
        "asian male": "아시아계 남성",
        "black": "검은색",
        "bleached": "탈색",
        "blonde": "금발",
        "brown": "갈색",
        "dyed": "염색한",
        "fair": "밝은색",
        "grey": "회색",
        "red": "붉은색",
        "silver": "은색",
        "elderly": "고령",
        "in their 20s": "20대",
        "in their 30s": "30대",
        "in their 40s": "40대",
        "in their 50s": "50대",
        "in their 60s": "60대",
        "middle aged": "중년",
        "young": "젊은",
        "athletic": "운동으로 다져진",
        "bigger build": "큰 체격",
        "heavy build": "큰 체격",
        "heavyset": "비만 체형",
        "medium build": "보통 체격",
        "muscular": "근육질",
        "slender": "마른 체격",
        "small build": "작은 체격",
        "5'0": "약 152cm",
        "5'1": "약 155cm",
        "5'10": "약 178cm",
        "5'11": "약 180cm",
        "5'2": "약 157cm",
        "5'3": "약 160cm",
        "5'4": "약 163cm",
        "5'5": "약 165cm",
        "5'6": "약 168cm",
        "5'7": "약 170cm",
        "5'8": "약 173cm",
        "5'9": "약 175cm",
        "6'0": "약 183cm",
        "6'1": "약 185cm",
        "6'2": "약 188cm",
        "6'3": "약 190cm",
        "6'4": "약 193cm",
        "6'5": "약 196cm",
        "6'6": "약 198cm",
        "6'7": "약 201cm",
        "6'8": "약 203cm",
        "体型肥胖": "비만 체형",
        "體型肥胖": "비만 체형",
        "肥胖体型": "비만 체형",
        "肥胖體型": "비만 체형",
        "体型魁梧": "큰 체격",
        "體型魁梧": "큰 체격",
        "体型健壮": "건장한 체형",
        "體型健壯": "건장한 체형",
        "年长": "고령",
        "年長": "고령",
        "20多岁的亚裔女性": "아시아계 여성 · 20대",
        "20多岁的亚裔男性": "아시아계 남성 · 20대",
        "20多岁的人，体型中等": "보통 체격 · 20대",
        "20多岁的人，体型健壮": "건장한 체형 · 20대",
        "20多岁的人，体型瘦小": "작은 체격 · 20대",
        "20多岁的人，体型肌肉型": "근육질 · 20대",
        "20多岁的人，体型肥胖": "비만 체형 · 20대",
        "20多岁的人，体型苗条": "마른 체형 · 20대",
        "20多岁的人，体型较壮硕": "큰 체격 · 20대",
        "20多岁的人，体型魁梧": "큰 체격 · 20대",
        "20多岁的女性，体型健壮": "여성 · 건장한 체형 · 20대",
        "20多岁的女性，体型瘦小": "여성 · 작은 체격 · 20대",
        "20多岁的拉丁裔女性": "라틴계 여성 · 20대",
        "20多岁的拉丁裔男性": "라틴계 남성 · 20대",
        "20多岁的混血女性": "혼혈 여성 · 20대",
        "20多岁的混血男性": "혼혈 남성 · 20대",
        "20多岁的男性，体型瘦小": "남성 · 작은 체격 · 20대",
        "20多岁的白人女性": "백인 여성 · 20대",
        "20多岁的白人男性": "백인 남성 · 20대",
        "20多岁的黑人女性": "흑인 여성 · 20대",
        "20多岁的黑人男性": "흑인 남성 · 20대",
        "30多岁的亚裔女性": "아시아계 여성 · 30대",
        "30多岁的亚裔男性": "아시아계 남성 · 30대",
        "30多岁的人，体型中等": "보통 체격 · 30대",
        "30多岁的人，体型健壮": "건장한 체형 · 30대",
        "30多岁的人，体型瘦小": "작은 체격 · 30대",
        "30多岁的人，体型肌肉型": "근육질 · 30대",
        "30多岁的人，体型肥胖": "비만 체형 · 30대",
        "30多岁的人，体型苗条": "마른 체형 · 30대",
        "30多岁的人，体型较壮硕": "큰 체격 · 30대",
        "30多岁的人，体型魁梧": "큰 체격 · 30대",
        "30多岁的女性，体型瘦小": "여성 · 작은 체격 · 30대",
        "30多岁的拉丁裔女性": "라틴계 여성 · 30대",
        "30多岁的拉丁裔男性": "라틴계 남성 · 30대",
        "30多岁的混血女性": "혼혈 여성 · 30대",
        "30多岁的混血男性": "혼혈 남성 · 30대",
        "30多岁的白人女性": "백인 여성 · 30대",
        "30多岁的白人男性": "백인 남성 · 30대",
        "30多岁的黑人女性": "흑인 여성 · 30대",
        "30多岁的黑人男性": "흑인 남성 · 30대",
        "40多岁的亚裔女性": "아시아계 여성 · 40대",
        "40多岁的亚裔男性": "아시아계 남성 · 40대",
        "40多岁的人，体型中等": "보통 체격 · 40대",
        "40多岁的人，体型健壮": "건장한 체형 · 40대",
        "40多岁的人，体型瘦小": "작은 체격 · 40대",
        "40多岁的人，体型肌肉型": "근육질 · 40대",
        "40多岁的人，体型肥胖": "비만 체형 · 40대",
        "40多岁的人，体型苗条": "마른 체형 · 40대",
        "40多岁的人，体型较壮硕": "큰 체격 · 40대",
        "40多岁的人，体型魁梧": "큰 체격 · 40대",
        "40多岁的拉丁裔女性": "라틴계 여성 · 40대",
        "40多岁的拉丁裔男性": "라틴계 남성 · 40대",
        "40多岁的混血女性": "혼혈 여성 · 40대",
        "40多岁的混血男性": "혼혈 남성 · 40대",
        "40多岁的白人女性": "백인 여성 · 40대",
        "40多岁的白人男性": "백인 남성 · 40대",
        "40多岁的黑人女性": "흑인 여성 · 40대",
        "40多岁的黑人男性": "흑인 남성 · 40대",
        "50多岁的亚裔女性": "아시아계 여성 · 50대",
        "50多岁的亚裔男性": "아시아계 남성 · 50대",
        "50多岁的人，体型中等": "보통 체격 · 50대",
        "50多岁的人，体型健壮": "건장한 체형 · 50대",
        "50多岁的人，体型瘦小": "작은 체격 · 50대",
        "50多岁的人，体型肌肉型": "근육질 · 50대",
        "50多岁的人，体型肥胖": "비만 체형 · 50대",
        "50多岁的人，体型苗条": "마른 체형 · 50대",
        "50多岁的人，体型较壮硕": "큰 체격 · 50대",
        "50多岁的人，体型魁梧": "큰 체격 · 50대",
        "50多岁的拉丁裔女性": "라틴계 여성 · 50대",
        "50多岁的拉丁裔男性": "라틴계 남성 · 50대",
        "50多岁的混血女性": "혼혈 여성 · 50대",
        "50多岁的混血男性": "혼혈 남성 · 50대",
        "50多岁的白人女性": "백인 여성 · 50대",
        "50多岁的白人男性": "백인 남성 · 50대",
        "50多岁的黑人女性": "흑인 여성 · 50대",
        "50多岁的黑人男性": "흑인 남성 · 50대",
        "60多岁的亚裔女性": "아시아계 여성 · 60대",
        "60多岁的亚裔男性": "아시아계 남성 · 60대",
        "60多岁的人，体型中等": "보통 체격 · 60대",
        "60多岁的人，体型健壮": "건장한 체형 · 60대",
        "60多岁的人，体型瘦小": "작은 체격 · 60대",
        "60多岁的人，体型肌肉型": "근육질 · 60대",
        "60多岁的人，体型肥胖": "비만 체형 · 60대",
        "60多岁的人，体型苗条": "마른 체형 · 60대",
        "60多岁的人，体型较壮硕": "큰 체격 · 60대",
        "60多岁的人，体型魁梧": "큰 체격 · 60대",
        "60多岁的女性，体型较壮硕": "여성 · 큰 체격 · 60대",
        "60多岁的拉丁裔女性": "라틴계 여성 · 60대",
        "60多岁的拉丁裔男性": "라틴계 남성 · 60대",
        "60多岁的混血女性": "혼혈 여성 · 60대",
        "60多岁的混血男性": "혼혈 남성 · 60대",
        "60多岁的白人女性": "백인 여성 · 60대",
        "60多岁的白人男性": "백인 남성 · 60대",
        "60多岁的黑人女性": "흑인 여성 · 60대",
        "60多岁的黑人男性": "흑인 남성 · 60대",
        "一名中年女性，体型中等": "여성 · 보통 체격 · 중년",
        "一名中等身材的黑人女性": "흑인 여성 · 보통 체격",
        "一名体型较壮硕的亚裔男性": "아시아계 남성 · 큰 체격",
        "一名体型较壮硕的白人男性": "백인 남성 · 큰 체격",
        "一名体型较壮硕的黑人女性": "흑인 여성 · 큰 체격",
        "一名体格健壮的拉丁裔女性": "라틴계 여성 · 건장한 체형",
        "中年男性，体型较壮硕": "남성 · 큰 체격 · 중년",
        "中年的人，体型中等": "보통 체격 · 중년",
        "中年的人，体型瘦小": "작은 체격 · 중년",
        "中年的人，体型较壮硕": "큰 체격 · 중년",
        "中年的人，体型魁梧": "큰 체격 · 중년",
        "中等": "보통 체격",
        "中等亚裔女性": "아시아계 여성 · 보통 체격",
        "中等亚裔男性": "아시아계 남성 · 보통 체격",
        "中等体型的亚裔男性": "아시아계 남성 · 보통 체격",
        "中等拉丁裔女性": "라틴계 여성 · 보통 체격",
        "中等拉丁裔男性": "라틴계 남성 · 보통 체격",
        "中等混血女性": "혼혈 여성 · 보통 체격",
        "中等混血男性": "혼혈 남성 · 보통 체격",
        "中等白人女性": "백인 여성 · 보통 체격",
        "中等白人男性": "백인 남성 · 보통 체격",
        "中等黑人女性": "흑인 여성 · 보통 체격",
        "中等黑人男性": "흑인 남성 · 보통 체격",
        "亚裔女性，体型瘦小": "아시아계 여성 · 작은 체격",
        "亚裔男性，体型瘦小": "아시아계 남성 · 작은 체격",
        "体型瘦小": "작은 체격",
        "体型瘦小的白人男性": "백인 남성 · 작은 체격",
        "体型瘦小的黑人男性": "흑인 남성 · 작은 체격",
        "体型较壮硕的拉丁裔男性": "라틴계 남성 · 큰 체격",
        "体型较壮硕的混血女性": "혼혈 여성 · 큰 체격",
        "体型较壮硕的黑人男性": "흑인 남성 · 큰 체격",
        "女性，40多岁，体型瘦小": "여성 · 작은 체격 · 40대",
        "女性，60多岁，体型瘦小": "여성 · 작은 체격 · 60대",
        "女性，中年，体型瘦小": "여성 · 작은 체격 · 중년",
        "女性，年轻，体型瘦小": "여성 · 작은 체격 · 젊은 나이",
        "女性，年长，体型瘦小": "여성 · 작은 체격 · 고령",
        "年轻女性，体型较壮硕": "여성 · 큰 체격 · 젊은 나이",
        "年轻男性，体格较壮硕": "남성 · 큰 체격 · 젊은 나이",
        "年轻的人，体型中等": "보통 체격 · 젊은 나이",
        "年轻的人，体型瘦小": "작은 체격 · 젊은 나이",
        "年轻的人，体型较壮硕": "큰 체격 · 젊은 나이",
        "年轻的人，体型魁梧": "큰 체격 · 젊은 나이",
        "年长的人，体型中等": "보통 체격 · 고령",
        "年长的人，体型瘦小": "작은 체격 · 고령",
        "年长的人，体型较壮硕": "큰 체격 · 고령",
        "年长的人，体型魁梧": "큰 체격 · 고령",
        "拉丁裔女性，体型瘦小": "라틴계 여성 · 작은 체격",
        "拉丁裔男性，体型瘦小": "라틴계 남성 · 작은 체격",
        "混血女性，体型瘦小": "혼혈 여성 · 작은 체격",
        "混血男性，体型瘦小": "혼혈 남성 · 작은 체격",
        "男性，中年，体型瘦小": "남성 · 작은 체격 · 중년",
        "男性，年轻，体型瘦小": "남성 · 작은 체격 · 젊은 나이",
        "男性，年长，体型瘦小": "남성 · 작은 체격 · 고령",
        "瘦小": "작은 체격",
        "瘦小亚裔女性": "아시아계 여성 · 작은 체격",
        "瘦小亚裔男性": "아시아계 남성 · 작은 체격",
        "瘦小拉丁裔女性": "라틴계 여성 · 작은 체격",
        "瘦小拉丁裔男性": "라틴계 남성 · 작은 체격",
        "瘦小混血女性": "혼혈 여성 · 작은 체격",
        "瘦小混血男性": "혼혈 남성 · 작은 체격",
        "瘦小白人女性": "백인 여성 · 작은 체격",
        "瘦小白人男性": "백인 남성 · 작은 체격",
        "瘦小黑人女性": "흑인 여성 · 작은 체격",
        "瘦小黑人男性": "흑인 남성 · 작은 체격",
        "白人女性，体型瘦小": "백인 여성 · 작은 체격",
        "白人男性，体型瘦小": "백인 남성 · 작은 체격",
        "较壮硕亚裔女性": "아시아계 여성 · 큰 체격",
        "较壮硕亚裔男性": "아시아계 남성 · 큰 체격",
        "较壮硕拉丁裔女性": "라틴계 여성 · 큰 체격",
        "较壮硕拉丁裔男性": "라틴계 남성 · 큰 체격",
        "较壮硕混血女性": "혼혈 여성 · 큰 체격",
        "较壮硕混血男性": "혼혈 남성 · 큰 체격",
        "较壮硕白人女性": "백인 여성 · 큰 체격",
        "较壮硕白人男性": "백인 남성 · 큰 체격",
        "较壮硕黑人女性": "흑인 여성 · 큰 체격",
        "较壮硕黑人男性": "흑인 남성 · 큰 체격",
        "魁梧亚裔女性": "아시아계 여성 · 큰 체격",
        "魁梧亚裔男性": "아시아계 남성 · 큰 체격",
        "魁梧拉丁裔女性": "라틴계 여성 · 큰 체격",
        "魁梧拉丁裔男性": "라틴계 남성 · 큰 체격",
        "魁梧混血女性": "혼혈 여성 · 큰 체격",
        "魁梧混血男性": "혼혈 남성 · 큰 체격",
        "魁梧白人女性": "백인 여성 · 큰 체격",
        "魁梧白人男性": "백인 남성 · 큰 체격",
        "魁梧黑人女性": "흑인 여성 · 큰 체격",
        "魁梧黑人男性": "흑인 남성 · 큰 체격",
        "黑人女性，体型瘦小": "흑인 여성 · 작은 체격",
        "黑人男性，体型瘦小": "흑인 남성 · 작은 체격"
    },
    "vehicle": {
        "三廂轎車": "세단",
        "交通工具不明": "이동 수단 미확인",
        "休旅車": "RV",
        "停在原地": "제자리 정차",
        "兩廂車": "해치백",
        "公共汽車": "버스",
        "前保险杆脱落": "앞 범퍼 떨어짐",
        "半掛卡車": "대형 트레일러 트럭",
        "单车": "자전거",
        "发动机损坏": "엔진 손상",
        "后保险杠脱落": "뒤 범퍼 떨어짐",
        "后视镜损坏": "사이드미러 파손",
        "向北行駛": "북쪽 이동",
        "向南行駛": "남쪽 이동",
        "向東北行駛": "북동쪽 이동",
        "向東南行駛": "남동쪽 이동",
        "向東行駛": "동쪽 이동",
        "向西北行駛": "북서쪽 이동",
        "向西南行駛": "남서쪽 이동",
        "向西行駛": "서쪽 이동",
        "囚犯運輸車": "죄수 수송차",
        "四輪越野車": "ATV",
        "大腳車": "몬스터 트럭",
        "定制車": "커스텀 차량",
        "小型貨車": "미니밴",
        "小型車": "소형차",
        "巨輪卡車": "몬스터 트럭",
        "引擎盖损坏": "보닛 파손",
        "引擎蓋損壞": "보닛 파손",
        "後保險槓脫落": "뒤 범퍼 떨어짐",
        "後視鏡損壞": "사이드미러 파손",
        "拖吊車": "견인차",
        "施工車輛": "건설 차량",
        "未确认车牌": "번호판 미확인",
        "未確認車牌": "번호판 미확인",
        "机车": "오토바이",
        "正在倒車": "후진 중",
        "正在倒车": "후진 중",
        "油罐車": "유조차",
        "油罐车": "유조차",
        "發動機損壞": "엔진 손상",
        "箱式卡車": "탑차",
        "箱式貨車": "탑차",
        "警用摩托車": "경찰 오토바이",
        "警用摩托车": "경찰 오토바이",
        "警用車輛": "경찰 차량",
        "超速行駛": "과속 중",
        "超速行驶": "과속 중",
        "車型不明": "차종 미확인",
        "車燈損壞": "차량 조명 파손",
        "車牌損壞": "번호판 파손",
        "車牌未知": "번호판 미확인",
        "車牌號碼不詳": "번호판 번호 미상",
        "車牌被拆除": "번호판 제거됨",
        "車牌被盜": "번호판 도난",
        "車牌被遮擋": "번호판 가려짐",
        "車身顏色不明": "차체 색상 미확인",
        "車輛失控": "차량 통제 불능",
        "輪胎損壞": "타이어 파손",
        "轎跑車": "쿠페",
        "车型不明": "차종 미확인",
        "车灯损坏": "차량 조명 파손",
        "车牌号码不详": "번호판 번호 미상",
        "车牌损坏": "번호판 파손",
        "车牌未知": "번호판 미확인",
        "车牌被拆除": "번호판 제거됨",
        "车牌被盗": "번호판 도난",
        "车牌被遮挡": "번호판 가려짐",
        "车身颜色不明": "차체 색상 미확인",
        "车辆失控": "차량 통제 불능",
        "轮胎损坏": "타이어 파손",
        "農業車輛": "농업용 차량",
        "迷你廂型車": "미니밴",
        "逆向行駛": "역주행 중",
        "逆向行驶": "역주행 중",
        "雙門轎車": "쿠페",
        "電動汽車": "전기차",
        "静止不动": "정차 상태",
        "靜止不動": "정차 상태",
        "顏色不明": "색상 미확인",
        "颜色不明": "색상 미확인",
        "车牌不明": "번호판 미확인",
        "車牌不明": "번호판 미확인",
        "车窗破碎": "차량 유리 파손",
        "車窗破碎": "차량 유리 파손",
        "车门损坏": "차량 문 파손",
        "車門損壞": "차량 문 파손",
        "车身有弹孔": "차체에 총탄 자국 있음",
        "車身有彈孔": "차체에 총탄 자국 있음",
        "前保险杠脱落": "앞 범퍼 떨어짐",
        "前保險槓脫落": "앞 범퍼 떨어짐",
        "前保險桿脫落": "앞 범퍼 떨어짐",
        "挡风玻璃破碎": "앞유리 파손",
        "擋風玻璃破碎": "앞유리 파손",
        "失去控制": "통제 불능",
        "正在逃离": "도주 중",
        "正在逃離": "도주 중",
        "已弃车": "차량 버림",
        "已棄車": "차량 버림",
        "停在路边": "길가에 정차",
        "停在路邊": "길가에 정차",
        "双门跑车": "2도어 스포츠카",
        "雙門跑車": "2도어 스포츠카",
        "四门轿车": "4도어 승용차",
        "四門轎車": "4도어 승용차",
        "高速行驶": "고속 주행 중",
        "高速行駛": "고속 주행 중",
        "全地形车": "ATV",
        "全地形車": "ATV",
        "四轮越野车": "ATV",
        "房车": "RV",
        "房車": "RV",
        "休旅车": "RV",
        "农用车": "농업용 차량",
        "農用車": "농업용 차량",
        "农业车辆": "농업용 차량",
        "救护车": "구급차",
        "救護車": "구급차",
        "装甲车": "장갑차",
        "裝甲車": "장갑차",
        "装甲运兵车": "병력 수송 장갑차",
        "裝甲運兵車": "병력 수송 장갑차",
        "装甲卡车": "장갑 트럭",
        "裝甲卡車": "장갑 트럭",
        "大型牵引车": "대형 트레일러 트럭",
        "大型牽引車": "대형 트레일러 트럭",
        "半挂卡车": "대형 트레일러 트럭",
        "箱式卡车": "탑차",
        "箱式货车": "탑차",
        "推土机": "불도저",
        "推土機": "불도저",
        "露营车": "캠핑카",
        "露營車": "캠핑카",
        "巡航摩托车": "초퍼 오토바이",
        "巡航摩托車": "초퍼 오토바이",
        "经典车": "클래식카",
        "經典車": "클래식카",
        "老爷车": "클래식카",
        "老爺車": "클래식카",
        "经典跑车": "클래식 스포츠카",
        "經典跑車": "클래식 스포츠카",
        "长途客车": "고속버스",
        "長途客車": "고속버스",
        "紧凑型车": "소형차",
        "緊湊型車": "소형차",
        "小型车": "소형차",
        "工程车": "건설 차량",
        "工程車": "건설 차량",
        "施工车辆": "건설 차량",
        "定制车": "커스텀 차량",
        "定製車": "커스텀 차량",
        "改装车": "커스텀 차량",
        "改裝車": "커스텀 차량",
        "送货卡车": "배송 트럭",
        "送貨卡車": "배송 트럭",
        "挖掘机": "굴착기",
        "挖掘機": "굴착기",
        "越野摩托车": "더트 바이크",
        "越野摩托車": "더트 바이크",
        "自卸卡车": "덤프트럭",
        "自卸卡車": "덤프트럭",
        "电动车": "전기차",
        "電動車": "전기차",
        "电动汽车": "전기차",
        "消防车辆": "소방 차량",
        "消防車輛": "소방 차량",
        "消防车": "소방차",
        "消防車": "소방차",
        "餐车": "푸드트럭",
        "餐車": "푸드트럭",
        "叉车": "지게차",
        "叉車": "지게차",
        "四轮摩托车": "사륜 바이크",
        "四輪摩托車": "사륜 바이크",
        "垃圾车": "쓰레기 수거차",
        "垃圾車": "쓰레기 수거차",
        "高尔夫球车": "골프 카트",
        "高爾夫球車": "골프 카트",
        "掀背车": "해치백",
        "掀背車": "해치백",
        "灵车": "영구차",
        "靈車": "영구차",
        "顶级超跑": "하이퍼카",
        "頂級超跑": "하이퍼카",
        "冰淇淋车": "아이스크림 트럭",
        "冰淇淋車": "아이스크림 트럭",
        "豪华车": "고급 차량",
        "豪華車": "고급 차량",
        "军用运输车": "군용 수송차",
        "軍用運輸車": "군용 수송차",
        "军用车辆": "군용 차량",
        "軍用車輛": "군용 차량",
        "小型客车": "미니밴",
        "小型客車": "미니밴",
        "代步车": "전동 스쿠터",
        "代步車": "전동 스쿠터",
        "怪兽卡车": "몬스터 트럭",
        "怪獸卡車": "몬스터 트럭",
        "巨轮卡车": "몬스터 트럭",
        "肌肉车": "머슬카",
        "肌肉車": "머슬카",
        "警车": "경찰 차량",
        "警車": "경찰 차량",
        "警用车辆": "경찰 차량",
        "囚车": "죄수 수송차",
        "囚車": "죄수 수송차",
        "囚犯运输车": "죄수 수송차",
        "赛车": "레이스카",
        "賽車": "레이스카",
        "骑乘式割草机": "승용 잔디깎이",
        "騎乘式割草機": "승용 잔디깎이",
        "校车": "스쿨버스",
        "校車": "스쿨버스",
        "踏板车": "스쿠터",
        "踏板車": "스쿠터",
        "运动摩托车": "스포츠 바이크",
        "運動摩托車": "스포츠 바이크",
        "超级跑车": "슈퍼카",
        "超級跑車": "슈퍼카",
        "超级摩托车": "슈퍼바이크",
        "超級摩托車": "슈퍼바이크",
        "特警车辆": "SWAT 차량",
        "特警車輛": "SWAT 차량",
        "坦克": "전차",
        "出租车": "택시",
        "出租車": "택시",
        "计程车": "택시",
        "計程車": "택시",
        "拖车": "견인차",
        "拖車": "견인차",
        "拖吊车": "견인차",
        "拖拉机": "트랙터",
        "拖拉機": "트랙터",
        "多用途车": "다목적 차량",
        "多用途車": "다목적 차량",
        "农药喷洒机": "농약 살포기",
        "農藥噴灑機": "농약 살포기",
        "喷气式飞机": "제트기",
        "噴氣式飛機": "제트기",
        "军用飞机": "군용기",
        "軍用飛機": "군용기",
        "军用直升机": "군용 헬기",
        "軍用直升機": "군용 헬기",
        "螺旋桨飞机": "프로펠러기",
        "螺旋槳飛機": "프로펠러기",
        "水上飞机": "수상 비행기",
        "水上飛機": "수상 비행기",
        "飞机": "비행기",
        "飛機": "비행기",
        "航空器": "항공기",
        "a crop duster": "농약 살포기",
        "crop duster": "농약 살포기",
        "a helicopter": "헬리콥터",
        "helicopter": "헬리콥터",
        "a jet": "제트기",
        "jet": "제트기",
        "a military aircraft": "군용기",
        "military aircraft": "군용기",
        "a military chopper": "군용 헬리콥터",
        "military chopper": "군용 헬리콥터",
        "a prop plane": "프로펠러기",
        "prop plane": "프로펠러기",
        "a seaplane": "수상 비행기",
        "seaplane": "수상 비행기",
        "an aircraft": "항공기",
        "aircraft": "항공기",
        "an airplane": "비행기",
        "airplane": "비행기",
        "a classic": "클래식카",
        "classic": "클래식카",
        "a classic sports car": "클래식 스포츠카",
        "classic sports car": "클래식 스포츠카",
        "a compact": "소형차",
        "compact": "소형차",
        "a convertible": "컨버터블",
        "convertible": "컨버터블",
        "a coupe": "쿠페",
        "coupe": "쿠페",
        "a custom": "커스텀 차량",
        "custom": "커스텀 차량",
        "a hatchback": "해치백",
        "hatchback": "해치백",
        "a hypercar": "하이퍼카",
        "hypercar": "하이퍼카",
        "a luxury vehicle": "고급 차량",
        "luxury vehicle": "고급 차량",
        "a minivan": "미니밴",
        "minivan": "미니밴",
        "a monster truck": "몬스터 트럭",
        "monster truck": "몬스터 트럭",
        "a muscle car": "머슬카",
        "muscle car": "머슬카",
        "a pickup": "픽업트럭",
        "pickup": "픽업트럭",
        "a race car": "레이스카",
        "race car": "레이스카",
        "a rally car": "랠리카",
        "rally car": "랠리카",
        "a sedan": "세단",
        "sedan": "세단",
        "a sports car": "스포츠카",
        "sports car": "스포츠카",
        "a station wagon": "스테이션 왜건",
        "station wagon": "스테이션 왜건",
        "a super car": "슈퍼카",
        "super car": "슈퍼카",
        "a truck": "트럭",
        "truck": "트럭",
        "a utility vehicle": "다목적 차량",
        "utility vehicle": "다목적 차량",
        "a van": "밴",
        "van": "밴",
        "an electric vehicle": "전기차",
        "electric vehicle": "전기차",
        "an offroad vehicle": "오프로드 차량",
        "offroad vehicle": "오프로드 차량",
        "a bf allander": "BF 올랜더",
        "bf allander": "BF 올랜더",
        "a bf arcturus": "BF 아크투루스",
        "bf arcturus": "BF 아크투루스",
        "a bf bandito": "BF 밴디토",
        "bf bandito": "BF 밴디토",
        "a bf greta": "BF 그레타",
        "bf greta": "BF 그레타",
        "a bf injection": "BF 인젝션",
        "bf injection": "BF 인젝션",
        "a benefactor dubsta": "베네팩터 덥스타",
        "benefactor dubsta": "베네팩터 덥스타",
        "a benefactor schafter": "베네팩터 샤프터",
        "benefactor schafter": "베네팩터 샤프터",
        "a benefactor schutzen": "베네팩터 슈첸",
        "benefactor schutzen": "베네팩터 슈첸",
        "a benefactor spritz": "베네팩터 스피리츠",
        "benefactor spritz": "베네팩터 스피리츠",
        "a benefactor xls": "베네팩터 XLS",
        "benefactor xls": "베네팩터 XLS",
        "a bravado banshee": "브라바도 밴시",
        "bravado banshee": "브라바도 밴시",
        "a bravado bison": "브라바도 바이슨",
        "bravado bison": "브라바도 바이슨",
        "a bravado bison 1800": "브라바도 바이슨 1800",
        "bravado bison 1800": "브라바도 바이슨 1800",
        "a bravado bison 3800": "브라바도 바이슨 3800",
        "bravado bison 3800": "브라바도 바이슨 3800",
        "a bravado bison 900": "브라바도 바이슨 900",
        "bravado bison 900": "브라바도 바이슨 900",
        "a bravado bogan": "브라바도 보건",
        "bravado bogan": "브라바도 보건",
        "a bravado buffalo": "브라바도 버팔로",
        "bravado buffalo": "브라바도 버팔로",
        "a bravado dorado": "브라바도 도라도",
        "bravado dorado": "브라바도 도라도",
        "a bravado gauntlet": "브라바도 건틀렛",
        "bravado gauntlet": "브라바도 건틀렛",
        "a bravado gresley xt": "브라바도 그레즐리 XT",
        "bravado gresley xt": "브라바도 그레즐리 XT",
        "a bravado minivan": "브라바도 미니밴",
        "bravado minivan": "브라바도 미니밴",
        "a bravado youga": "브라바도 요우가",
        "bravado youga": "브라바도 요우가",
        "a bravado youga xl": "브라바도 요우가 XL",
        "bravado youga xl": "브라바도 요우가 XL",
        "a buckingham jubilee": "버킹엄 주빌리",
        "buckingham jubilee": "버킹엄 주빌리",
        "a buckingham windsor": "버킹엄 윈저",
        "buckingham windsor": "버킹엄 윈저",
        "a canis crawler": "카니스 크롤러",
        "canis crawler": "카니스 크롤러",
        "a canis kamacho": "카니스 카마초",
        "canis kamacho": "카니스 카마초",
        "a canis mesa": "카니스 메사",
        "canis mesa": "카니스 메사",
        "a classique stallion": "클라시크 스탈리온",
        "classique stallion": "클라시크 스탈리온",
        "a coil raiden": "코일 라이덴",
        "coil raiden": "코일 라이덴",
        "a declasse akane": "디클라스 아카네",
        "declasse akane": "디클라스 아카네",
        "a declasse bobcat xl": "디클라스 밥캣 XL",
        "declasse bobcat xl": "디클라스 밥캣 XL",
        "a declasse burrito": "디클라스 부리토",
        "declasse burrito": "디클라스 부리토",
        "a declasse declasse 500": "디클라스 디클라스 500",
        "declasse declasse 500": "디클라스 디클라스 500",
        "a declasse impaler": "디클라스 임페일러",
        "declasse impaler": "디클라스 임페일러",
        "a declasse mamba gt": "디클라스 맘바 GT",
        "declasse mamba gt": "디클라스 맘바 GT",
        "a declasse merit lx": "디클라스 메리트 LX",
        "declasse merit lx": "디클라스 메리트 LX",
        "a declasse parkland": "디클라스 파크랜드",
        "declasse parkland": "디클라스 파크랜드",
        "a declasse picador": "디클라스 피카도르",
        "declasse picador": "디클라스 피카도르",
        "a declasse rancher": "디클라스 랜처",
        "declasse rancher": "디클라스 랜처",
        "a declasse tulip": "디클라스 튤립",
        "declasse tulip": "디클라스 튤립",
        "a declasse vamos": "디클라스 바모스",
        "declasse vamos": "디클라스 바모스",
        "a declasse vigero": "디클라스 비게로",
        "declasse vigero": "디클라스 비게로",
        "a declasse walton": "디클라스 왈튼",
        "declasse walton": "디클라스 왈튼",
        "a declasse yosemite": "디클라스 요세미티",
        "declasse yosemite": "디클라스 요세미티",
        "a declasse yosemite 1500": "디클라스 요세미티 1500",
        "declasse yosemite 1500": "디클라스 요세미티 1500",
        "a dinka blista": "딩카 블리스타",
        "dinka blista": "딩카 블리스타",
        "a dinka chavos xs": "딩카 차보스 XS",
        "dinka chavos xs": "딩카 차보스 XS",
        "a dinka sugoi": "딩카 스고이",
        "dinka sugoi": "딩카 스고이",
        "a dundreary chino": "던드레리 치노",
        "dundreary chino": "던드레리 치노",
        "a dundreary landstalker": "던드레리 랜드스토커",
        "dundreary landstalker": "던드레리 랜드스토커",
        "a fathom fr36": "파톰 FR36",
        "fathom fr36": "파톰 FR36",
        "a gallivanter baller": "갈리밴터 볼러",
        "gallivanter baller": "갈리밴터 볼러",
        "a granforma zorrusso": "그랑포르마 조러쏘",
        "granforma zorrusso": "그랑포르마 조러쏘",
        "a grotti carbonizzare": "그로티 카르보니자르",
        "grotti carbonizzare": "그로티 카르보니자르",
        "a grotti cheetah": "그로티 치타",
        "grotti cheetah": "그로티 치타",
        "a grotti itali rsx": "그로티 이탈리 RSX",
        "grotti itali rsx": "그로티 이탈리 RSX",
        "a karin asterope": "캐런 아스트로프",
        "karin asterope": "캐런 아스트로프",
        "a karin contender": "캐런 컨텐더",
        "karin contender": "캐런 컨텐더",
        "a karin feroci": "캐런 페로시",
        "karin feroci": "캐런 페로시",
        "a karin futo": "캐런 후토",
        "karin futo": "캐런 후토",
        "a karin intruder": "캐런 인트루더",
        "karin intruder": "캐런 인트루더",
        "a karin rebel": "캐런 레블",
        "karin rebel": "캐런 레블",
        "a karin vivante": "캐런 비반테",
        "karin vivante": "캐런 비반테",
        "a maibatsu penumbra": "마이바츠 페넘브라",
        "maibatsu penumbra": "마이바츠 페넘브라",
        "a maibatsu penumbra ff": "마이바츠 페넘브라 FF",
        "maibatsu penumbra ff": "마이바츠 페넘브라 FF",
        "a mer-can outlaw": "머캔 아웃로",
        "mer-can outlaw": "머캔 아웃로",
        "a pegassi infernus": "페가시 인퍼너스",
        "pegassi infernus": "페가시 인퍼너스",
        "a pegassi tempesta": "페가시 템페스타",
        "pegassi tempesta": "페가시 템페스타",
        "a pegassi toros": "페가시 토로스",
        "pegassi toros": "페가시 토로스",
        "a pegassi vitello": "페가시 비텔로",
        "pegassi vitello": "페가시 비텔로",
        "a pfister comet": "피스터 코메트",
        "pfister comet": "피스터 코메트",
        "a pfister growler": "피스터 그라울러",
        "pfister growler": "피스터 그라울러",
        "a pfister neon": "피스터 네온",
        "pfister neon": "피스터 네온",
        "a piccia furia": "피치아 퓨리아",
        "piccia furia": "피치아 퓨리아",
        "a progen emerus": "프로젠 에메루스",
        "progen emerus": "프로젠 에메루스",
        "a schyster deviant": "샤이스터 디비언트",
        "schyster deviant": "샤이스터 디비언트",
        "a schyster pmp 700": "샤이스터 PMP 700",
        "schyster pmp 700": "샤이스터 PMP 700",
        "a schyster woodland": "샤이스터 우드랜드",
        "schyster woodland": "샤이스터 우드랜드",
        "a sirius sungrazer": "시리우스 선그레이저",
        "sirius sungrazer": "시리우스 선그레이저",
        "a sirius transgressor": "시리우스 트랜스그레서",
        "sirius transgressor": "시리우스 트랜스그레서",
        "a truffade thrax": "트루페이드 트랙스",
        "truffade thrax": "트루페이드 트랙스",
        "a vapid aleutian": "바피드 알류샨",
        "vapid aleutian": "바피드 알류샨",
        "a vapid caracara": "바피드 카라카라",
        "vapid caracara": "바피드 카라카라",
        "a vapid dominator": "바피드 도미네이터",
        "vapid dominator": "바피드 도미네이터",
        "a vapid dominator buggy": "바피드 도미네이터 버기",
        "vapid dominator buggy": "바피드 도미네이터 버기",
        "a vapid dominator classic": "바피드 도미네이터 클래식",
        "vapid dominator classic": "바피드 도미네이터 클래식",
        "a vapid ganado": "바피드 가나도",
        "vapid ganado": "바피드 가나도",
        "a vapid hustler": "바피드 허슬러",
        "vapid hustler": "바피드 허슬러",
        "a vapid lowline": "바피드 로우라인",
        "vapid lowline": "바피드 로우라인",
        "a vapid marshall": "바피드 마셜",
        "vapid marshall": "바피드 마셜",
        "a vapid montagne": "바피드 몽타뉴",
        "vapid montagne": "바피드 몽타뉴",
        "a vapid montagne xl": "바피드 몽타뉴 XL",
        "vapid montagne xl": "바피드 몽타뉴 XL",
        "a vapid reclaimer": "바피드 리클레이머",
        "vapid reclaimer": "바피드 리클레이머",
        "a vapid reclaimer classic": "바피드 리클레이머 클래식",
        "vapid reclaimer classic": "바피드 리클레이머 클래식",
        "a vapid riata": "바피드 리아타",
        "vapid riata": "바피드 리아타",
        "a vapid riata classic": "바피드 리아타 클래식",
        "vapid riata classic": "바피드 리아타 클래식",
        "a vapid rumpo": "바피드 럼포",
        "vapid rumpo": "바피드 럼포",
        "a vapid sandking xt": "바피드 샌드킹 XT",
        "vapid sandking xt": "바피드 샌드킹 XT",
        "a vapid shifter": "바피드 시프터",
        "vapid shifter": "바피드 시프터",
        "a vapid slamvan": "바피드 슬램밴",
        "vapid slamvan": "바피드 슬램밴",
        "a vapid speedo": "바피드 스피도",
        "vapid speedo": "바피드 스피도",
        "a vapid stanier": "바피드 스태니어",
        "vapid stanier": "바피드 스태니어",
        "a vapid stanier g2": "바피드 스태니어 G2",
        "vapid stanier g2": "바피드 스태니어 G2",
        "a willard": "윌라드",
        "willard": "윌라드",
        "a willard grouse": "윌라드 그라우스",
        "willard grouse": "윌라드 그라우스",
        "a willard lasso": "윌라드 라소",
        "willard lasso": "윌라드 라소",
        "a kit car": "조립식 차량",
        "kit car": "조립식 차량",
        "an albany buccaneer": "알바니 버커니어",
        "albany buccaneer": "알바니 버커니어",
        "an albany cavalcade": "알바니 카발케이드",
        "albany cavalcade": "알바니 카발케이드",
        "an albany devanity": "알바니 디베니티",
        "albany devanity": "알바니 디베니티",
        "an albany emperor": "알바니 엠페러",
        "albany emperor": "알바니 엠페러",
        "an albany hermes": "알바니 헤르메스",
        "albany hermes": "알바니 헤르메스",
        "an albany manana": "알바니 마나나",
        "albany manana": "알바니 마나나",
        "an albany primo": "알바니 프리모",
        "albany primo": "알바니 프리모",
        "an albany vstr": "알바니 V-STR",
        "albany vstr": "알바니 V-STR",
        "an annis elegy": "아니스 엘레지",
        "annis elegy": "아니스 엘레지",
        "an annis hellion": "아니스 헬리온",
        "annis hellion": "아니스 헬리온",
        "an ascot paragon": "애스콧 파라곤",
        "ascot paragon": "애스콧 파라곤",
        "an imponte phoenix": "임폰테 피닉스",
        "imponte phoenix": "임폰테 피닉스",
        "an imponte ruiner": "임폰테 루이너",
        "imponte ruiner": "임폰테 루이너",
        "an invetero coquette": "인베테로 코켓",
        "invetero coquette": "인베테로 코켓",
        "an obey animus": "오베이 애니머스",
        "obey animus": "오베이 애니머스",
        "an obey drafter": "오베이 드래프터",
        "obey drafter": "오베이 드래프터",
        "an obey tailgater": "오베이 테일게이터",
        "obey tailgater": "오베이 테일게이터",
        "an ocelot jugular": "오셀럿 저귤라",
        "ocelot jugular": "오셀럿 저귤라",
        "an ubermacht apoc": "우베르막트 APOC",
        "ubermacht apoc": "우베르막트 APOC",
        "an ubermacht cypher": "우베르막트 사이퍼",
        "ubermacht cypher": "우베르막트 사이퍼",
        "an ubermacht reblagts": "우베르막트 레블라 GTS",
        "ubermacht reblagts": "우베르막트 레블라 GTS",
        "an ubermacht sentinel": "우베르막트 센티넬",
        "ubermacht sentinel": "우베르막트 센티넬",
        "a bicycle": "자전거",
        "bicycle": "자전거",
        "a mobility scooter": "전동 스쿠터",
        "mobility scooter": "전동 스쿠터",
        "a mountain bike": "산악 자전거",
        "mountain bike": "산악 자전거",
        "a rental bike": "대여 자전거",
        "rental bike": "대여 자전거",
        "a scooter": "스쿠터",
        "scooter": "스쿠터",
        "an e-bike": "전기 자전거",
        "e-bike": "전기 자전거",
        "a pwc": "개인용 수상 오토바이",
        "pwc": "개인용 수상 오토바이",
        "a boat": "보트",
        "boat": "보트",
        "a coastguard vessel": "해안경비대 선박",
        "coastguard vessel": "해안경비대 선박",
        "a fishing boat": "어선",
        "fishing boat": "어선",
        "a kayak": "카약",
        "kayak": "카약",
        "a military boat": "군용 보트",
        "military boat": "군용 보트",
        "a military vessel": "군용 선박",
        "military vessel": "군용 선박",
        "a personal watercraft": "개인용 수상 오토바이",
        "personal watercraft": "개인용 수상 오토바이",
        "a powerboat": "모터보트",
        "powerboat": "모터보트",
        "a sailboat": "요트",
        "sailboat": "요트",
        "a speedboat": "고속 보트",
        "speedboat": "고속 보트",
        "a superyacht": "슈퍼요트",
        "superyacht": "슈퍼요트",
        "a yacht": "요트",
        "yacht": "요트",
        "an airboat": "에어보트",
        "airboat": "에어보트",
        "a chopper": "초퍼 오토바이",
        "chopper": "초퍼 오토바이",
        "a dirt bike": "더트 바이크",
        "dirt bike": "더트 바이크",
        "a four wheeler": "사륜 바이크",
        "four wheeler": "사륜 바이크",
        "a motorcycle": "오토바이",
        "motorcycle": "오토바이",
        "a sports bike": "스포츠 바이크",
        "sports bike": "스포츠 바이크",
        "a superbike": "슈퍼바이크",
        "superbike": "슈퍼바이크",
        "a big rig": "대형 트레일러 트럭",
        "big rig": "대형 트레일러 트럭",
        "a box truck": "탑차",
        "box truck": "탑차",
        "a bulldozer": "불도저",
        "bulldozer": "불도저",
        "a bus": "버스",
        "bus": "버스",
        "a camper van": "캠핑카",
        "camper van": "캠핑카",
        "a coach": "고속버스",
        "coach": "고속버스",
        "a construction vehicle": "건설 차량",
        "construction vehicle": "건설 차량",
        "a delivery truck": "배송 트럭",
        "delivery truck": "배송 트럭",
        "a digger": "굴착기",
        "digger": "굴착기",
        "a dump truck": "덤프트럭",
        "dump truck": "덤프트럭",
        "a fire department vehicle": "소방 차량",
        "fire department vehicle": "소방 차량",
        "a fire truck": "소방차",
        "fire truck": "소방차",
        "a food truck": "푸드트럭",
        "food truck": "푸드트럭",
        "a forklift": "지게차",
        "forklift": "지게차",
        "a garbage truck": "쓰레기 수거차",
        "garbage truck": "쓰레기 수거차",
        "a golf cart": "골프 카트",
        "golf cart": "골프 카트",
        "a hearse": "영구차",
        "hearse": "영구차",
        "a military transport": "군용 수송차",
        "military transport": "군용 수송차",
        "a military vehicle": "군용 차량",
        "military vehicle": "군용 차량",
        "a police vehicle": "경찰 차량",
        "police vehicle": "경찰 차량",
        "a prison transport": "죄수 수송차",
        "prison transport": "죄수 수송차",
        "a riding lawnmower": "승용 잔디깎이",
        "riding lawnmower": "승용 잔디깎이",
        "a school bus": "스쿨버스",
        "school bus": "스쿨버스",
        "a swat vehicle": "SWAT 차량",
        "swat vehicle": "SWAT 차량",
        "a tank": "전차",
        "tank": "전차",
        "a taxi": "택시",
        "taxi": "택시",
        "a tow truck": "견인차",
        "tow truck": "견인차",
        "a tractor": "트랙터",
        "tractor": "트랙터",
        "an agricultural vehicle": "농업용 차량",
        "agricultural vehicle": "농업용 차량",
        "an ambulance": "구급차",
        "ambulance": "구급차",
        "an armored car": "장갑차",
        "armored car": "장갑차",
        "an armored personnel carrier": "병력 수송 장갑차",
        "armored personnel carrier": "병력 수송 장갑차",
        "an armored truck": "장갑 트럭",
        "armored truck": "장갑 트럭",
        "an ice cream truck": "아이스크림 트럭",
        "ice cream truck": "아이스크림 트럭",
        "declasse granger 3600 lx": "디클라스 그레인저 3600LX",
        "emperor sultan": "엠페러 술탄",
        "emperor vectre": "엠페러 벡터",
        "pfister astron": "피스터 아스트론",
        "driving a big rig": "대형 트레일러 트럭 운전 중",
        "driving a box truck": "탑차 운전 중",
        "driving a bulldozer": "불도저 운전 중",
        "driving a bus": "버스 운전 중",
        "driving a camper van": "캠핑카 운전 중",
        "driving a classic": "클래식카 운전 중",
        "driving a classic sports car": "클래식 스포츠카 운전 중",
        "driving a coach": "고속버스 운전 중",
        "driving a compact": "소형차 운전 중",
        "driving a construction vehicle": "건설 차량 운전 중",
        "driving a convertible": "컨버터블 운전 중",
        "driving a coupe": "쿠페 운전 중",
        "driving a custom": "커스텀 차량 운전 중",
        "driving a delivery truck": "배송 트럭 운전 중",
        "driving a digger": "굴착기 운전 중",
        "driving a dump truck": "덤프트럭 운전 중",
        "driving a fire department vehicle": "소방 차량 운전 중",
        "driving a fire truck": "소방차 운전 중",
        "driving a garbage truck": "쓰레기 수거차 운전 중",
        "driving a golf cart": "골프 카트 운전 중",
        "driving a hatchback": "해치백 운전 중",
        "driving a hearse": "영구차 운전 중",
        "driving a hypercar": "하이퍼카 운전 중",
        "driving a lawnmower": "잔디깎이 운전 중",
        "driving a luxury vehicle": "고급 차량 운전 중",
        "driving a military transport": "군용 수송차 운전 중",
        "driving a military vehicle": "군용 차량 운전 중",
        "driving a minivan": "미니밴 운전 중",
        "driving a mobility scooter": "전동 스쿠터 운전 중",
        "driving a monster truck": "몬스터 트럭 운전 중",
        "driving a muscle car": "머슬카 운전 중",
        "driving a pickup": "픽업트럭 운전 중",
        "driving a police vehicle": "경찰 차량 운전 중",
        "driving a prison transport": "죄수 수송차 운전 중",
        "driving a race car": "레이스카 운전 중",
        "driving a rally car": "랠리카 운전 중",
        "driving a school bus": "스쿨버스 운전 중",
        "driving a sedan": "세단 운전 중",
        "driving a semi": "세미트럭 운전 중",
        "driving a sports car": "스포츠카 운전 중",
        "driving a station wagon": "스테이션 왜건 운전 중",
        "driving a super car": "슈퍼카 운전 중",
        "driving a swat vehicle": "SWAT 차량 운전 중",
        "driving a tank": "전차 운전 중",
        "driving a taxi": "택시 운전 중",
        "driving a tow truck": "견인차 운전 중",
        "driving a tractor": "트랙터 운전 중",
        "driving a tractor cab": "트랙터 헤드 운전 중",
        "driving a tractor trailer": "트랙터 트레일러 운전 중",
        "driving a truck": "트럭 운전 중",
        "driving a utility vehicle": "다목적 차량 운전 중",
        "driving a van": "밴 운전 중",
        "driving an rv": "RV 운전 중",
        "driving an suv": "SUV 운전 중",
        "driving an agricultural vehicle": "농업용 차량 운전 중",
        "driving an ambulance": "구급차 운전 중",
        "driving an armored personnel carrier": "병력 수송 장갑차 운전 중",
        "driving an armored truck": "장갑 트럭 운전 중",
        "driving an electric vehicle": "전기차 운전 중",
        "driving an offroad vehicle": "오프로드 차량 운전 중",
        "riding a bmx": "BMX 자전거 탑승 중",
        "riding a bicycle": "자전거 탑승 중",
        "riding a chopper": "초퍼 오토바이 탑승 중",
        "riding a dirt bike": "더트 바이크 탑승 중",
        "riding a four wheeler": "사륜 바이크 탑승 중",
        "riding a mobility scooter": "전동 스쿠터 탑승 중",
        "riding a motorcycle": "오토바이 탑승 중",
        "riding a mountain bike": "산악 자전거 탑승 중",
        "riding a rental bike": "대여 자전거 탑승 중",
        "riding a scooter": "스쿠터 탑승 중",
        "riding a sports bike": "스포츠 바이크 탑승 중",
        "riding a superbike": "슈퍼바이크 탑승 중",
        "riding an atv": "ATV 탑승 중",
        "riding an e-bike": "전기 자전거 탑승 중",
        "riding an electric motorcycle": "전기 오토바이 탑승 중",
        "in a big rig": "대형 트레일러 트럭 탑승 중",
        "in a box truck": "탑차 탑승 중",
        "in a bulldozer": "불도저 탑승 중",
        "in a bus": "버스 탑승 중",
        "in a camper van": "캠핑카 탑승 중",
        "in a classic": "클래식카 탑승 중",
        "in a classic sports car": "클래식 스포츠카 탑승 중",
        "in a coach": "고속버스 탑승 중",
        "in a compact": "소형차 탑승 중",
        "in a construction vehicle": "건설 차량 탑승 중",
        "in a convertible": "컨버터블 탑승 중",
        "in a coupe": "쿠페 탑승 중",
        "in a custom": "커스텀 차량 탑승 중",
        "in a delivery truck": "배송 트럭 탑승 중",
        "in a digger": "굴착기 탑승 중",
        "in a dump truck": "덤프트럭 탑승 중",
        "in a fire department vehicle": "소방 차량 탑승 중",
        "in a fire truck": "소방차 탑승 중",
        "in a garbage truck": "쓰레기 수거차 탑승 중",
        "in a golf cart": "골프 카트 탑승 중",
        "in a hatchback": "해치백 탑승 중",
        "in a hearse": "영구차 탑승 중",
        "in a hypercar": "하이퍼카 탑승 중",
        "in a lawnmower": "잔디깎이 탑승 중",
        "in a luxury vehicle": "고급 차량 탑승 중",
        "in a military transport": "군용 수송차 탑승 중",
        "in a military vehicle": "군용 차량 탑승 중",
        "in a minivan": "미니밴 탑승 중",
        "in a mobility scooter": "전동 스쿠터 탑승 중",
        "in a monster truck": "몬스터 트럭 탑승 중",
        "in a muscle car": "머슬카 탑승 중",
        "in a pickup": "픽업트럭 탑승 중",
        "in a police vehicle": "경찰 차량 탑승 중",
        "in a prison transport": "죄수 수송차 탑승 중",
        "in a race car": "레이스카 탑승 중",
        "in a rally car": "랠리카 탑승 중",
        "in a school bus": "스쿨버스 탑승 중",
        "in a sedan": "세단 탑승 중",
        "in a semi": "세미트럭 탑승 중",
        "in a sports car": "스포츠카 탑승 중",
        "in a station wagon": "스테이션 왜건 탑승 중",
        "in a super car": "슈퍼카 탑승 중",
        "in a swat vehicle": "SWAT 차량 탑승 중",
        "in a tank": "전차 탑승 중",
        "in a taxi": "택시 탑승 중",
        "in a tow truck": "견인차 탑승 중",
        "in a tractor": "트랙터 탑승 중",
        "in a tractor cab": "트랙터 헤드 탑승 중",
        "in a tractor trailer": "트랙터 트레일러 탑승 중",
        "in a truck": "트럭 탑승 중",
        "in a utility vehicle": "다목적 차량 탑승 중",
        "in a van": "밴 탑승 중",
        "in an rv": "RV 탑승 중",
        "in an suv": "SUV 탑승 중",
        "in an agricultural vehicle": "농업용 차량 탑승 중",
        "in an ambulance": "구급차 탑승 중",
        "in an armored personnel carrier": "병력 수송 장갑차 탑승 중",
        "in an armored truck": "장갑 트럭 탑승 중",
        "in an electric vehicle": "전기차 탑승 중",
        "in an offroad vehicle": "오프로드 차량 탑승 중",
        "on a bmx": "BMX 자전거 탑승 중",
        "on a bicycle": "자전거 탑승 중",
        "on a chopper": "초퍼 오토바이 탑승 중",
        "on a dirt bike": "더트 바이크 탑승 중",
        "on a four wheeler": "사륜 바이크 탑승 중",
        "on a mobility scooter": "전동 스쿠터 탑승 중",
        "on a motorcycle": "오토바이 탑승 중",
        "on a mountain bike": "산악 자전거 탑승 중",
        "on a rental bike": "대여 자전거 탑승 중",
        "on a scooter": "스쿠터 탑승 중",
        "on a sports bike": "스포츠 바이크 탑승 중",
        "on a superbike": "슈퍼바이크 탑승 중",
        "on an atv": "ATV 탑승 중",
        "on an e-bike": "전기 자전거 탑승 중",
        "on an electric motorcycle": "전기 오토바이 탑승 중",
        "顶级超级跑车": "하이퍼카",
        "頂級超級跑車": "하이퍼카",
        "小型汽车": "소형차",
        "小型汽車": "소형차",
        "风扇推进平底船": "에어보트",
        "風扇推進平底船": "에어보트",
        "动力艇": "파워보트",
        "動力艇": "파워보트",
        "军用船艇": "군용 보트",
        "軍用船艇": "군용 보트",
        "水上摩托艇": "제트스키",
        "厢型车": "밴",
        "廂型車": "밴",
        "大脚车": "몬스터 트럭",
        "轿跑车": "쿠페",
        "迷你厢型车": "미니밴",
        "汽车": "자동차",
        "suv": "SUV",
        "受损": "손상됨",
        "受損": "손상됨",
        "damaged": "손상됨",
        "严重损坏": "심하게 파손됨",
        "嚴重損壞": "심하게 파손됨",
        "trashed": "심하게 파손됨",
        "冒烟": "연기 발생",
        "冒煙": "연기 발생",
        "smoking": "연기 발생",
        "车身有凹痕": "차체 찌그러짐",
        "車身有凹痕": "차체 찌그러짐",
        "dented": "차체 찌그러짐",
        "撞毁": "충돌로 파손됨",
        "撞毀": "충돌로 파손됨",
        "wrecked": "충돌로 파손됨",
        "改装过": "개조됨",
        "改裝過": "개조됨",
        "向东行驶": "동쪽 이동",
        "向西行驶": "서쪽 이동",
        "向南行驶": "남쪽 이동",
        "向北行驶": "북쪽 이동",
        "向东北行驶": "북동쪽 이동",
        "向东南行驶": "남동쪽 이동",
        "向西北行驶": "북서쪽 이동",
        "向西南行驶": "남서쪽 이동",
        "eastbound": "동쪽 이동",
        "westbound": "서쪽 이동",
        "northbound": "북쪽 이동",
        "southbound": "남쪽 이동"
    },
    "location": {
        "120號路上的卷餅大王": "120번 도로 타코 밤",
        "120號路上的晚寧沙地的常青商場": "120번 도로 웨이닝 샌즈 에버그린 몰",
        "120號路上的格里芬靶場": "120번 도로 그리핀 사격장",
        "120號路上的箭頭加油站": "120번 도로 애로우 주유소",
        "120號路上的罪惡戴爾郡水污染控制廠": "120번 도로 바이스데일 수질오염 처리 시설",
        "120號路上的羅恩加油站": "120번 도로 론 주유소",
        "120號路上的阿爾法加油站": "120번 도로 알파 주유소",
        "120號路上的黑色雄鷹": "120번 도로 블랙 이글",
        "13號包房": "팔러 13호",
        "183號路上的卷餅大王": "183번 도로 타코 밤",
        "183號路上的巨人國際生產場地": "183번 도로 골리앗 글로벌 생산 시설",
        "183號路上的希羅加油站": "183번 도로 제로 주유소",
        "183號路上的新秀汽車旅館": "183번 도로 스탈릿 모텔",
        "183號路上的豪氏乳業": "183번 도로 하우 낙농장",
        "183號路上的阿爾法加油站": "183번 도로 알파 주유소",
        "183號路上的雷奧奈達州立監獄": "183번 도로 리오나이다 주립 교도소",
        "25號路上的joyeria empenos": "25번 도로 호예리아 엠페뇨스",
        "25號路上的voyages航運": "25번 도로 보야지스 해운",
        "25號路上的垃圾轉運服務、填埋與回收設施": "25번 도로 웨이스트 트랜스퍼 서비스 매립 및 재활용 시설",
        "25號路上的希羅加油站": "25번 도로 제로 주유소",
        "25號路上的環球石油fuel倉庫": "25번 도로 글로브 오일 연료 저장소",
        "25號路上的美國國家郵政服務": "25번 도로 미국 우편 서비스",
        "25號路上的阿爾法租賃行": "25번 도로 알파 렌털",
        "27號路上的安柏西亞的火車站": "27번 도로 앰브로시아 기차역",
        "27號路上的安柏西亞跳蚤市場": "27번 도로 앰브로시아 벼룩시장",
        "27號路上的渴狼酒吧": "27번 도로 더 서스티 울프",
        "27號路旁的高爾夫球場": "27번 도로 골프장 인근",
        "32號路上的rodger牧場與射擊場": "32번 도로 로저스 목장 및 사격장",
        "35號路上的auto shop服務與維修": "35번 도로 자동차 정비 및 수리점",
        "35號路上的c.h.o電器": "35번 도로 C.H.O. 가전제품점",
        "35號路上的florence and公司": "35번 도로 플로렌스 앤 코",
        "35號路上的pedro's patch": "35번 도로 페드로스 패치",
        "35號路上的典當城": "35번 도로 폰 시티",
        "35號路上的凱恩雜貨店": "35번 도로 케인 식료품점",
        "35號路上的安柏西亞警察局": "35번 도로 앰브로시아 경찰서",
        "35號路上的希羅加油站": "35번 도로 제로 주유소",
        "35號路上的戴夫快休": "35번 도로 데이브스 피트 스톱",
        "35號路上的椋鳥隊長理髮店": "35번 도로 캡틴 스탈링스 이발소",
        "35號路上的海濱銀行": "35번 도로 쇼어프런트",
        "35號路上的羅恩加油站": "35번 도로 론 주유소",
        "35號路上的聯合糖晶工廠": "35번 도로 얼라이드 크리스털 공장",
        "35號路上的聯合糖晶糖廠": "35번 도로 얼라이드 크리스털 제당 공장",
        "35號路上的路易斯二手車": "35번 도로 루이스 중고차 매장",
        "404 號路上的 24-7": "404번 도로 24-7",
        "404號路上的24-7": "404번 도로 24-7",
        "404號路上的ormond島國家海岸警衛隊": "404번 도로 오먼드 섬 해안경비대",
        "404號路上的powells construction用品供應": "404번 도로 파월스 건축자재점",
        "404號路上的ron oil便利店": "404번 도로 론 오일 편의점",
        "404號路上的亞洲融合菜": "404번 도로 아시안 퓨전",
        "404號路上的亨德森醫療中心": "404번 도로 헨더슨 의료 센터",
        "404號路上的傑克叔叔酒行": "404번 도로 엉클 잭스 주류점",
        "404號路上的典當與槍械": "404번 도로 폰 앤 건",
        "404號路上的十字路口公園小商場": "404번 도로 크로스로드 파크 미니몰",
        "404號路上的奧爾得尼喬氏三明治": "404번 도로 올더니 조스",
        "404號路上的廢棄工廠": "404번 도로 폐공장",
        "404號路上的游戲部落": "404번 도로 게임 호드",
        "404號路上的珍珠屋髮廊": "404번 도로 펄 하우스 미용실",
        "404號路上的箭頭加油站": "404번 도로 애로우 주유소",
        "404號路上的羅恩加油站": "404번 도로 론 주유소",
        "404號路上的艾弗里典當": "404번 도로 에이버리 전당포",
        "404號路上的荒原越野": "404번 도로 웨이스트랜드 오프로드",
        "404號路上的蓋爾霍恩港警察局": "404번 도로 포트 겔혼 경찰서",
        "404號路上的蓋爾霍恩賽車公園": "404번 도로 겔혼 모터스포츠 공원",
        "404號路上的達爾歡購": "404번 도로 데일스 숍웰",
        "404號路上的鞋部落": "404번 도로 위 해브 슈즈",
        "45號路上的farmer scrumpy's red apple果園": "45번 도로 파머 스크럼피스 레드 애플 과수원",
        "45號路上的hillcroft pasture格里森preparation設施": "45번 도로 힐크로프트 패스처 그레이슨 준비 시설",
        "45號路上的喬喬魚餌店": "45번 도로 조조스 낚시 미끼점",
        "45號路上的天眼通靈": "45번 도로 서드 아이 사이킥",
        "628號路上的24-7加油站": "628번 도로 24-7 주유소",
        "628號路上的卷餅大王": "628번 도로 타코 밤",
        "628號路上的希羅加油站": "628번 도로 제로 주유소",
        "628號路上的斷橡牧場": "628번 도로 브로큰 오크 목장",
        "70號路上的安柏西亞農場": "70번 도로 앰브로시아 농장",
        "70號路上的希羅加油站": "70번 도로 제로 주유소",
        "70號路上的熱力滑移卡丁車場": "70번 도로 핫 스키즈 고카트장",
        "70號路上的罪惡城international機場": "70번 도로 바이스 시티 국제공항",
        "70號路上的麥基特里克農場": "70번 도로 맥키트릭 농장",
        "70號路與35號路的交叉口": "70번 도로 및 35번 도로 교차로",
        "73號路上的雷尼餐館": "73번 도로 레니스 식당",
        "97號路上的lpl變電站": "97번 도로 LPL 변전소",
        "97號路上的ron石油": "97번 도로 론 오일",
        "97號路上的serrano建材供應": "97번 도로 세라노 건축자재점",
        "97號路上的serrano建材供應店": "97번 도로 세라노 건축자재점",
        "97號路上的the harrelson建築": "97번 도로 더 해럴슨 빌딩",
        "97號路上的vargo加油站": "97번 도로 바르고스 주유소",
        "97號路上的備得倍汽車維修店": "97번 도로 고잉 스페어 자동차 정비소",
        "97號路上的嗦皮士": "97번 도로 십스터",
        "97號路上的托雷利麵包坊": "97번 도로 토레리 브레드",
        "97號路上的派克金融中心": "97번 도로 파이커 금융 센터",
        "97號路上的海景公寓": "97번 도로 비스타 알 마르 아파트",
        "97號路上的潛水用品": "97번 도로 다이빙 용품점",
        "97號路上的爆蓋": "97번 도로 파핀 캡스",
        "97號路上的移動通信塔": "97번 도로 통신탑",
        "97號路上的罪惡城市民中心": "97번 도로 바이스 시민 센터",
        "97號路上的罪惡戴爾郡消防救援站35號": "97번 도로 바이스데일 카운티 35번 소방 구조대",
        "97號路上的胖鴿餐廳": "97번 도로 라스 팔로마스 식당",
        "97號路上的藏金窟": "97번 도로 볼트",
        "97號路上的辣媽咖啡廳": "97번 도로 맘마 시타스",
        "97號路上的雷奧奈達highway patrol": "97번 도로 리오나이다 고속도로 순찰대",
        "97號路上的魯莫科斯應急服務站69號": "97번 도로 루먹스 응급 서비스 69번 센터",
        "9號路上的blanc and giroux": "9번 도로 블랑 앤 지루",
        "9號路上的buck珠寶店與當鋪": "9번 도로 벅스 보석점 및 전당포",
        "9號路上的sanders廢物回收": "9번 도로 샌더스 폐품 처리장",
        "9號路上的scrap and salvage車庫": "9번 도로 스크랩 앤 샐비지 차고",
        "9號路上的丹尼爾修車行": "9번 도로 대니얼스 자동차 정비소",
        "9號路上的佐拉阿姨靈魂美食": "9번 도로 앤트 졸라스 소울 푸드",
        "9號路上的塞繆爾木工": "9번 도로 새뮤얼스 목공소",
        "9號路上的斯科普兄弟回收": "9번 도로 스코르펜 브라더스 재활용 센터",
        "9號路上的沃金斯汽配": "9번 도로 왓킨스 자동차 부품점",
        "9號路上的無限大廈": "9번 도로 인피니티 타워",
        "9號路上的珠光廣場": "데코 플라자 온 9",
        "9號路上的箭頭加油站": "9번 도로 애로우 주유소",
        "9號路上的繭足": "9번 도로 캘러스",
        "9號路上的罪惡城賭場": "9번 도로 바이스 시티 카지노",
        "9號路上的罪惡戴爾郡警察局": "9번 도로 바이스데일 경찰서",
        "9號路上的羅瓦爾珠寶行": "9번 도로 로발 주얼리",
        "9號路上的蓋爾霍恩港的火車站": "9번 도로 포트 겔혼 기차역",
        "9號路上的蓋爾霍恩游藝集市": "9번 도로 겔혼 유원지",
        "9號路上的薩雷娜平價商店": "9번 도로 사레나스 할인점",
        "9號路上的費魯喬·圖齊": "9번 도로 페루초 투치",
        "9號路上的阿爾法大廈": "9번 도로 알파 타워",
        "9號路上的隆班銀行": "9번 도로 LOM 은행",
        "9號路上的飢渴海狸便利店": "9번 도로 이거 비버 익스프레스",
        "[道路名稱未識別]上的安柏西亞農場": "[도로명 인식 불가] 앰브로시아 농장",
        "agricore mining集團": "애그리코어 광업 그룹",
        "augie會計事務所": "오기스 회계 사무소",
        "auto shop服務與維修": "자동차 정비 및 수리점",
        "beacon lane市場": "비컨 레인 마켓",
        "breeze鋪路工程": "브리즈 포장 공사",
        "buck珠寶店與當鋪": "벅스 보석점 및 전당포",
        "buddies汽車配件店": "버디스 자동차 부품점",
        "c.h.o電器": "C.H.O. 가전제품점",
        "cash flow發薪日貸款": "캐시 플로 페이데이 론",
        "chang thai and壽司店": "창 타이 앤 스시",
        "cooper and sons航運": "쿠퍼 앤 선즈 해운",
        "cornhill農場": "콘힐 농장",
        "dawson農場": "도슨 농장",
        "djb造船廠": "DJB 조선소",
        "dolly and darrell zimmermann停車場": "돌리 앤 대럴 짐머만 주차장",
        "down time咖啡館": "다운 타임 카페",
        "down town當鋪": "다운타운 전당포",
        "draper refinery工廠": "드레이퍼 정제 공장",
        "d街上的orquidea咖啡館": "D 스트리트 카페 오르키데아",
        "d街上的藍莊": "D 스트리트 블루 햄릿",
        "evelyn andrews古玩店與收藏品店": "에벌린 앤드루스 골동품 및 수집품점",
        "farmer scrumpy's red apple果園": "파머 스크럼피스 레드 애플 과수원",
        "fonseca廣場": "폰세카 플라자",
        "forelock馬廄": "포어록 마구간",
        "freightfate貨運與倉儲公司": "프레이트페이트 화물 및 보관 서비스",
        "gibson兄弟合作銀行": "깁슨 형제 협동 은행",
        "grime fighters restoration服務": "그라임 파이터스 복구 서비스",
        "hamlet community藥店": "햄릿 지역 약국",
        "hamlet traders當鋪": "햄릿 트레이더스 전당포",
        "hardin road shopping區": "하딘 로드 상업 지구",
        "harper simmons法律服務": "하퍼 시먼스 법률 사무소",
        "henry j edwards airport辦公樓": "헨리 J 에드워즈 공항 사무실",
        "hillcroft pasture格里森preparation設施": "힐크로프트 패스처 그레이슨 준비 시설",
        "icegem diamonds and鐘錶店": "아이스젬 다이아몬드 및 시계",
        "international online unlimited銀行": "인터내셔널 온라인 언리미티드",
        "jdm國際": "J.D.M 인터내셔널",
        "jet set lifestyle攝影工作室": "제트 세트 라이프스타일 사진관",
        "june進出口公司": "준 수출입 회사",
        "keep safe工業倉儲": "킵 세이프 산업용 창고",
        "lpl海龜角發電站": "LPL 토터스 헤드 발전소",
        "lpl變電站": "LPL 변전소",
        "lpl變電站建築": "LPL 변전소 건물",
        "mala exotic fruit農場": "말라 열대 과일 농장",
        "mariana餐廳": "마리아나스 카페테리아",
        "modern industry設計": "모던 인더스트리 디자인",
        "morell農場": "모렐 농장",
        "new wave customs and維修": "뉴 웨이브 커스텀 및 정비소",
        "oldcross農場": "올드크로스 농장",
        "ormond島國家海岸警衛隊": "오먼드 섬 해안경비대",
        "orquidea咖啡館": "카페 오르키데아",
        "paradise房車營地與露營地": "파라다이스 RV 공원 및 캠핑장",
        "paul fisher and sons海鮮店": "폴 피셔 앤 선즈 해산물점",
        "perez美髮沙龍": "살롱 페레스",
        "pierson農場": "피어슨 농장",
        "plus停車場": "플러스 파킹",
        "powell's construction and lumber用品供應": "파월스 건축 및 목재 용품점",
        "powells construction用品供應": "파월스 건축자재점",
        "redlands農場": "레드랜즈 농장",
        "ripe pick'ns農場": "라이프 피킨스 농장",
        "rodger牧場與射擊場": "로저스 목장 및 사격장",
        "saber貨物運輸": "세이버 화물 및 해운",
        "safe hands commercial倉儲": "세이프 핸즈 상업용 보관소",
        "sago palm建築公司": "사고 팜 건설",
        "saint vitus醫療中心": "세인트 비투스 의료 센터",
        "sanders廢物回收": "샌더스 폐품 처리장",
        "sauerbrey's plumbing服務與配件": "사워브리스 배관 서비스 및 부품",
        "sawyer's diving and廢物回收": "소이어스 잠수 및 인양",
        "scrap and salvage車庫": "스크랩 앤 샐비지 차고",
        "sea brisket燒烤店": "시 브리스킷 그릴",
        "serrano建材供應": "세라노 건축자재점",
        "shoreman shipbuilding and船塢": "쇼어맨 조선소 및 보트 야드",
        "sloppy molly船塢牡蠣店": "슬로피 몰리스 부두 굴 요리점",
        "steven strachan建築公司": "스티븐 스트라칸 건설",
        "the bloom農場": "더 블룸 농장",
        "the harrelson建築": "더 해럴슨 빌딩",
        "the lost mines of wonder island紀念品商店": "더 로스트 마인스 오브 원더 아일랜드 기념품점",
        "the侵內酒店": "더 브레이크 인",
        "the雷奧奈達brewing公司": "리오나이다 양조 회사",
        "three needles recreation區域": "스리 니들스 휴양지",
        "trailings輸送帶隧道": "트레일링스 컨베이어 터널",
        "transport security服務": "트랜스포트 시큐리티 서비스",
        "valentin古巴餐廳": "발렌틴스 쿠바 요리점",
        "vinnie's towing車庫": "비니스 견인 차고",
        "vortex and percy雜貨店": "보텍스 앤 퍼시스 잡화점",
        "voyages航運": "보야지스 해운",
        "walker畜牧農場": "워커 축산 농장",
        "water treatment plant倉庫": "수처리장 창고",
        "watkins公園": "왓킨스 공원",
        "watson marina boat維修": "왓슨 마리나 보트 정비소",
        "wave外科醫生診所": "웨이브 서전",
        "westview汽車公司": "웨스트뷰 모터스",
        "xyz市場": "XYZ 마켓",
        "ziggy's auto鈑金維修店": "지기스 자동차 차체 정비소",
        "上岸紀念品": "워시드 어쇼어 기념품점",
        "中倫納德郡": "레너드 카운티 중부",
        "中凱莉郡": "켈리 카운티 중부",
        "中心商場": "센트로 쇼핑몰",
        "丹尼爾修車行": "대니얼스 자동차 정비소",
        "亞洲融合菜": "아시안 퓨전",
        "亞班尼hotel and yacht夜店": "알바니 호텔 및 요트 클럽",
        "亨德森醫療中心": "헨더슨 의료 센터",
        "亮晶電子公司": "크리스털 전자제품점",
        "住宅": "주택",
        "佐拉阿姨靈魂美食": "앤트 졸라스 소울 푸드",
        "佩嘉西residences北樓": "페가시 레지던스 북쪽 타워",
        "佩嘉西residences南樓": "페가시 레지던스 남쪽 타워",
        "佩頓報廢場中心": "페이튼스 폐품 처리장",
        "佳品船舶深度清潔": "그란 칼리다드 엔 보트 디테일링",
        "來一口": "그러비스",
        "倫納德郡": "레너드 카운티",
        "倫納德郡治安官辦公室": "레너드 카운티 보안관청",
        "傍灣區": "베이사이드",
        "傍灣區閣樓公寓": "베이사이드 로프트 콘도",
        "傍灣車道上的fonseca廣場": "베이사이드 드라이브 폰세카 플라자",
        "傍灣車道上的丹克沃斯父子": "베이사이드 드라이브 댕크워스 앤 선즈",
        "傍灣車道上的佩嘉西residences北樓": "베이사이드 드라이브 페가시 레지던스 북쪽 타워",
        "傍灣車道上的佩嘉西residences南樓": "베이사이드 드라이브 페가시 레지던스 남쪽 타워",
        "傍灣車道上的希羅加油站": "베이사이드 드라이브 제로 주유소",
        "傍灣車道上的滿飽珠": "베이사이드 드라이브 마블스",
        "傍灣車道上的破竹體育": "베이사이드 드라이브 포디엄 스포츠",
        "傍灣車道上的罪七公寓健身房": "베이사이드 드라이브 바이스 세븐 콘도 체육관",
        "傍灣車道上的辣媽咖啡廳": "베이사이드 드라이브 맘마 시타스",
        "傑克叔叔酒行": "엉클 잭스 주류점",
        "傑克遜小路上的特羅曼超市": "잭슨 레인 트롯먼스 슈퍼마켓",
        "傑克遜小路上的雅各布酒館": "잭슨 레인 제이컵스 선술집",
        "傑克遜軍火—武裝國度": "잭슨 총포상 - 아뮤네이션",
        "備得倍汽車維修店": "고잉 스페어 자동차 정비소",
        "先鋒時尚": "오 쿠랑",
        "克羅基特道上的帥披": "크로켓 테라스 슬링어",
        "克羅基特道上的幻想": "크로켓 테라스 이마지나치오네",
        "克羅基特道上的挑這撿那": "크로켓 테라스 디스 댓",
        "克羅基特道上的梅扎塞加意式咖啡": "크로켓 테라스 메차세가 에스프레소",
        "克羅基特道上的羅賓森烘焙": "크로켓 테라스 로빈슨스 베이커리",
        "克羅基特道上的蔻嘉利": "크로켓 테라스 코브가리",
        "克萊爾造型": "헤어 바이 클레어",
        "克里奧羅路上的雷奧奈達carrier倉儲區": "크리오요 웨이 리오나이다 캐리어 창고",
        "全福銀行": "플리카 은행",
        "全閃耀": "올 댓 글리터스",
        "八月山農場": "어거스트 힐 농장",
        "共享辦公": "코스페이스",
        "具体位置不明": "정확한 위치 미확인",
        "具體位置不明": "정확한 위치 미확인",
        "典當城": "폰 시티",
        "典當與槍械": "폰 앤 건",
        "冷杉莊園資本": "퍼크로프트 캐피털",
        "凡人之圈紋身店": "모털 코일스 타투",
        "凱恩雜貨店": "케인 식료품점",
        "凱莉郡": "켈리 카운티",
        "切拉芙麗餐廳": "셰 러블리 식당",
        "切斯提蒂大街上的卷餅大王": "채스티티 애비뉴 타코 밤",
        "切斯提蒂大街上的至強電子": "채스티티 애비뉴 임파워드 전자제품점",
        "切斯提蒂大街上的貝爾鎮商場": "채스티티 애비뉴 벨빌 상가",
        "加气站": "가스 충전소",
        "加泰羅尼亞礁島": "카탈란 키",
        "加泰羅尼亞路上的上岸紀念品": "카탈란 웨이 워시드 어쇼어 기념품점",
        "加泰羅尼亞路上的奶大王": "카탈란 웨이 밀크 킹",
        "加泰羅尼亞路上的愛滿奇": "카탈란 웨이 러브먼치",
        "加泰羅尼亞路上的達陣區": "카탈란 웨이 엔드존",
        "加萊里納街上的諾瓦修車行": "갈레리나 스트리트 노바 자동차 정비소",
        "勒羅伊小店": "리로이스",
        "勞森報廢場": "로슨스 폐품 처리장",
        "北凱莉郡": "켈리 카운티 북부",
        "北康寧翰車道上的卡普里警察局": "북부 커닝햄 드라이브 카프리 경찰서",
        "北康寧翰車道上的火山咖啡公司": "북부 커닝햄 드라이브 볼케이노 커피 회사",
        "北康寧翰車道上的繭足": "북부 커닝햄 드라이브 캘러스",
        "北康寧翰車道上的費魯喬·圖齊": "북부 커닝햄 드라이브 페루초 투치",
        "北溪車道上的bump and grind咖啡店": "노스브룩 드라이브 범프 앤 그라인드 커피",
        "北溪車道上的加勒比美食": "노스브룩 드라이브 캐리비안 퀴진",
        "北溪車道上的商業街": "노스브룩 드라이브 상가",
        "北溪車道上的希羅加油站": "노스브룩 드라이브 제로 주유소",
        "北溪車道上的帕洛公寓": "노스브룩 드라이브 팔러 아파트",
        "北溪車道上的海濱銀行": "노스브룩 드라이브 쇼어프런트",
        "北溪車道上的超有墨": "노스브룩 드라이브 하이퍼 잉크",
        "北溪車道上的軍刀貨運配送中心": "노스브룩 드라이브 세이버 해운 물류 센터",
        "北溪車道上的麗人沙龍": "노스브룩 드라이브 살롱 벨",
        "北溪車道上的黎各便利店": "노스브룩 드라이브 리코스 편의점",
        "北罪惡大街上的down town當鋪": "북부 바이스 애비뉴 다운타운 전당포",
        "北罪惡大街上的icegem diamonds and鐘錶店": "북부 바이스 애비뉴 아이스젬 다이아몬드 및 시계",
        "北罪惡大街上的xyz市場": "북부 바이스 애비뉴 XYZ 마켓",
        "北罪惡大街上的九幺九": "북부 바이스 애비뉴 NINE1NINE",
        "北罪惡大街上的多洛斯名車租賃": "북부 바이스 애비뉴 돌로스 고급차 대여점",
        "北罪惡大街上的手機國度": "북부 바이스 애비뉴 셀폰 존",
        "北罪惡大街上的極速探查": "북부 바이스 애비뉴 퀵스코프",
        "北罪惡大街上的理查森珠寶鑽石": "북부 바이스 애비뉴 리처드슨 귀금속 및 다이아몬드",
        "北罪惡大街上的環球石油加油站": "북부 바이스 애비뉴 글로브 오일 주유소",
        "北罪惡大街上的穿心紋身": "북부 바이스 애비뉴 크로스 마이 하트 타투",
        "北罪惡大街上的阿卡迪亞大廈": "북부 바이스 애비뉴 아르카디아 타워",
        "北邊大街上的埃斯塔克之家": "노스사이드 애비뉴 메종 에스타크",
        "北邊大街上的愛知": "노스사이드 애비뉴 아이치",
        "北邊大街上的愛知公寓露天健身房": "노스사이드 애비뉴 아이치 콘도 야외 체육관",
        "北邊大街上的沃石豪斯": "노스사이드 애비뉴 더 워시 하우스",
        "北邊大街上的紅棕櫚公寓": "노스사이드 애비뉴 크림슨 팜스 콘도",
        "北邊大街上的罪惡海灘警察局": "노스사이드 애비뉴 바이스 비치 경찰서",
        "十字路口公園小商場": "크로스로드 파크 미니몰",
        "千槍萬彈！": "건즈 어플렌티",
        "卓越廣場": "엑셀시어 플라자",
        "南凱莉郡": "켈리 카운티 남부",
        "南區": "사우스사이드",
        "南區ubermacht dealers": "사우스사이드 우베르막트 대리점",
        "南康寧翰車道上的chang thai and壽司店": "남부 커닝햄 드라이브 창 타이 앤 스시",
        "南康寧翰車道上的evelyn andrews古玩店與收藏品店": "남부 커닝햄 드라이브 에벌린 앤드루스 골동품 및 수집품점",
        "南康寧翰車道上的伍德哈奇": "남부 커닝햄 드라이브 우드해치",
        "南康寧翰車道上的卡普里經典美式肌肉車車庫": "남부 커닝햄 드라이브 카프리 클래식 아메리칸 머슬 정비소",
        "南康寧翰車道上的微微素食熟食與烘焙店": "남부 커닝햄 드라이브 비비스 비건 델리 및 베이커리",
        "南康寧翰車道上的戰車酒店": "남부 커닝햄 드라이브 채리엇 호텔",
        "南康寧翰車道上的里米尼商場": "남부 커닝햄 드라이브 리미니 몰",
        "南罪惡大街上的bayview公寓": "남부 바이스 애비뉴 베이뷰 아파트",
        "南罪惡大街上的international online unlimited銀行": "남부 바이스 애비뉴 인터내셔널 온라인 언리미티드",
        "南罪惡大街上的傑克叔叔酒行": "남부 바이스 애비뉴 엉클 잭스 주류점",
        "南罪惡大街上的德莫拉酒鋪dj stage": "남부 바이스 애비뉴 보데가 데 모라 DJ 무대",
        "南罪惡大街上的無疆國家銀行": "남부 바이스 애비뉴 신프론테라 국립은행",
        "南罪惡大街上的特科斯塔北地鐵站": "남부 바이스 애비뉴 테퀘스타 북부 지하철역",
        "南罪惡大街上的特科斯塔地鐵站": "남부 바이스 애비뉴 테퀘스타 지하철역",
        "南罪惡大街上的賓友": "남부 바이스 애비뉴 빔유",
        "南罪惡大街上的邦納溫泉酒店": "남부 바이스 애비뉴 배너 호텔 앤 스파",
        "南罪惡大街上的阿爾法運動": "남부 바이스 애비뉴 알파 스포츠",
        "南罪惡戴爾郡": "바이스데일 카운티 남부",
        "南運河街上的lpl海龜角發電站": "남부 커낼 스트리트 LPL 토터스 헤드 발전소",
        "南風": "사우스윈드",
        "博蒙特大街上的千槍萬彈！": "보몬트 애비뉴 건즈 어플렌티",
        "卡利多尼亞大道上的oldcross農場": "칼레도니아 대로 올드크로스 농장",
        "卡利多尼亞大道上的希羅加油站": "칼레도니아 대로 제로 주유소",
        "卡利多尼亞大道上的戰術槍支專營店": "칼레도니아 대로 택티컬 아울렛 총기점",
        "卡拉加山地公園": "칼라가산 공원",
        "卡普里乡村具乐部": "카프리 컨트리 클럽",
        "卡普里火車站": "카프리 기차역",
        "卡普里經典美式肌肉車車庫": "카프리 클래식 아메리칸 머슬 정비소",
        "卡普里鄉村俱樂部": "카프리 컨트리 클럽",
        "卡歷博手錶與珠寶": "캘리버 시계 및 보석점",
        "卡波電器": "카포 가전제품점",
        "卡爾德隆大街上的阿波羅石料": "칼데로네 애비뉴 아폴로 골재",
        "卡特礦業公司": "카터 광산 회사",
        "卡瑪德文社區中心": "카마르 데번 커뮤니티 센터",
        "卡貝加街上的adella whittaker公寓": "카베가 스트리트 아델라 휘태커 콘도",
        "卡貝加街上的比里甜": "카베가 스트리트 리커티 스플릿",
        "卷餅大王": "타코 밤",
        "厚顏叛徒": "더 치키 뮤티니어",
        "厚顏叛徒音樂台": "더 치키 뮤티니어 음악 판매대",
        "吃得飽漢堡": "버거 샷",
        "吉歐迪餐廳": "주디스 식당",
        "名流汽車進口商": "스테이터스 자동차 수입점",
        "君康藥房": "파르마시아 투 살루드",
        "命運咖啡": "페이츠 브루",
        "和諧車道上的cellerica empowerment中心": "하모니 드라이브 셀레리카 역량 강화 센터",
        "哈努多卷餅": "타코 호누도",
        "哈姆雷特典當行": "햄릿 전당포",
        "哈姆雷特工業倉儲": "햄릿 산업용 창고",
        "哈姆雷特廢品": "햄릿 폐품 처리장",
        "哈姆雷特舊衣店": "햄릿 중고품점",
        "哈瑟韋公寓": "해서웨이 아파트",
        "喬喬魚餌店": "조조스 낚시 미끼점",
        "嗨土泥地俱樂部": "스릴빌리 머드 클럽",
        "嗨土泥地具乐部": "스릴빌리 머드 클럽",
        "噴漆室": "페이 앤 스프레이",
        "嚼個爽": "더 촘프 스톱",
        "國家海岸警衛隊": "해안경비대",
        "園生水培農業": "호티그로 수경재배",
        "圖羅德混凝土公司": "튜로 블록 회사",
        "土泉車道上的24-7加油站": "샐로 스프링스 드라이브 24-7 주유소",
        "土泉車道上的採石場": "샐로 스프링스 드라이브 채석장",
        "土泉車道上的滿飽珠": "샐로 스프링스 드라이브 마블스",
        "地下停車場": "지하 주차장",
        "地下停车场": "지하 주차장",
        "垃圾轉運服務、填埋與回收設施": "웨이스트 트랜스퍼 서비스 매립 및 재활용 시설",
        "埃內斯托典當行": "에르네스토스 전당포",
        "埃斯卡萊拉街上的harper公寓": "에스칼레라 스트리트 하퍼 아파트",
        "埃斯卡萊拉街上的大洋海灣公寓": "에스칼레라 스트리트 오션 베이 아파트",
        "埃斯卡萊拉街上的巫毒提基": "에스칼레라 스트리트 부두 티키",
        "埃斯卡萊拉街上的黑點紋身": "에스칼레라 스트리트 블랙 스폿 타투",
        "堅毅路上的water treatment plant倉庫": "퍼시스턴스 로드 수처리장 창고",
        "堅毅路上的貝爾鎮水處理廠": "퍼시스턴스 로드 벨빌시 수처리 시설",
        "塔拉羅科lumber公司": "탈랄로코 목재 회사",
        "塔拉羅科湖畔度假村": "탈랄로코 레이크사이드 리조트",
        "塔拉羅科湖路上的塔拉羅科lumber公司": "탈랄로코 호수 로드 탈랄로코 목재 회사",
        "塔拉羅科湖路上的塔拉羅科湖畔度假村": "탈랄로코 호수 로드 탈랄로코 레이크사이드 리조트",
        "塔拉羅科湖路上的芬恩小餐館與魚餌": "탈랄로코 호수 로드 핀스 식당 및 낚시 미끼점",
        "塔拉羅科湖路旁的私人院落": "탈랄로코 호수 로드 사유지 단지 인근",
        "塞壬寶箱": "더 사이렌스 체스트",
        "塞維爾塔": "세비야 타워",
        "塞繆爾木工": "새뮤얼스 목공소",
        "塢景環道上的罪惡城市政廳": "마리나 비스타 서클 바이스 시티 시청",
        "墨水人魚": "더 잉크드 머메이드",
        "墳場紋身": "본야드 타투",
        "壯膽酒行": "더치 커리지",
        "多拉多典當行": "도라도 전당포",
        "多洛斯名車租賃": "돌로스 고급차 대여점",
        "大佬保齡球": "킹핀 볼링장",
        "大喬靚車": "빅 조스 오토 글로우",
        "大圍欄": "스톡야드",
        "大圍欄305": "스톡 305",
        "大圍欄hotrods": "스톡야드 핫로드",
        "大平原路上的buddies汽車配件店": "그레이트 플레인 로드 버디스 자동차 부품점",
        "大洋海灘": "오션 비치",
        "大洋海灘sixth and harper": "오션 비치 식스 앤 하퍼",
        "大洋海灘的the haymarket": "오션 비치 헤이마켓",
        "大洋海灘酒行": "오션 비치 주류점",
        "大草澤": "그래스리버스",
        "大草澤游客中心": "그래스리버스 방문자 센터",
        "大草澤牧場": "그래스리버스 목장",
        "大西洋大街上的來一口": "애틀랜틱 애비뉴 그러비스",
        "大西洋大街上的全福銀行": "애틀랜틱 애비뉴 플리카",
        "大西洋大街上的命運咖啡": "애틀랜틱 애비뉴 페이츠 브루",
        "大西洋大街上的塞維爾塔": "애틀랜틱 애비뉴 세비야 타워",
        "大西洋大街上的家之豪華公寓": "애틀랜틱 애비뉴 지아 고급 콘도",
        "大西洋大街上的希羅加油站": "애틀랜틱 애비뉴 제로 주유소",
        "大西洋大街上的拉維萊特": "애틀랜틱 애비뉴 라 빌레트",
        "大西洋大街上的易擇電子": "애틀랜틱 애비뉴 이지 일렉트로닉스",
        "大西洋大街上的海岸紀念品": "애틀랜틱 애비뉴 코스털 기념품점",
        "大西洋大街上的海牛汽車旅館": "애틀랜틱 애비뉴 매너티 모텔",
        "大西洋大街上的漢密爾頓酒店": "애틀랜틱 애비뉴 해밀턴 호텔",
        "大西洋大街上的考爾德之家": "애틀랜틱 애비뉴 칼더 하우스",
        "大西洋大街上的菲茨傑拉德": "애틀랜틱 애비뉴 더 피츠제럴드",
        "大西洋大街上的諾拉": "애틀랜틱 애비뉴 놀라",
        "大西洋大街上的費魯喬·圖齊": "애틀랜틱 애비뉴 페루초 투치",
        "大西洋大街上的超寶貴！市場": "애틀랜틱 애비뉴 수페르프레시오스 마켓",
        "大西洋大街上的達陣區": "애틀랜틱 애비뉴 엔드존",
        "大西洋大街上的馬歇爾珠寶": "애틀랜틱 애비뉴 마셜스",
        "天堂出租車": "파라다이스 택시",
        "天堂環道上的灌籃酒吧": "파라디소 서클 덩크스 바",
        "天堂環道上的鬩神星": "파라디소 서클 에리스",
        "天眼通靈": "서드 아이 사이킥",
        "天鵝絨棕櫚行政汽車旅館": "벨벳 팜 이그제큐티브 모텔",
        "太陽帶公路上的24-7加油站": "선벨트 고속도로 24-7 주유소",
        "太陽帶公路上的三巡酒行": "선벨트 고속도로 스리 시츠 주류점",
        "太陽帶公路與卡里普索大街的交叉口": "선벨트 고속도로 및 칼립소 애비뉴 교차로",
        "夹竹桃大道上的绿叶林克斯乡村具乐部": "올리앤더 대로 리프 링크스 컨트리 클럽",
        "夾竹桃大道上的綠葉林克斯鄉村俱樂部": "올리앤더 대로 리프 링크스 컨트리 클럽",
        "奧卡拉豪庭": "오칼라 코트",
        "奧洛夫物流": "오를로프 물류",
        "奧爾得尼喬氏三明治": "올더니 조스",
        "奧科拉路上的帕爾默漁業": "오콜라 웨이 파머 수산",
        "奧齊烏斯酒店": "오지우스 호텔",
        "好價電氣用品": "베스트 프라이스드 전기용품점",
        "好噠倉儲批發": "라이토 캐시 앤 캐리",
        "如沙歲月輔助生活養老院": "샌즈 오브 타임 생활 지원 시설",
        "威利維修中心": "윌리스 정비 센터",
        "威望軍火": "프레스티지 총기점",
        "媽媽味道咖啡廳": "라 마드레 카페테리아",
        "子午線公寓": "메리디언 아파트",
        "孔雀灣地鐵站": "피콕 베이 지하철역",
        "孔雀灣墨紋": "피콕 베이 잉크",
        "孔雀珠寶": "피콕",
        "安娜貝爾酒店與套房": "애너벨 호텔 앤 스위트",
        "安柏西亞": "앰브로시아",
        "安柏西亞畜牧農場": "앰브로시아 가축 농장",
        "安柏西亞的火車站": "앰브로시아 기차역",
        "安柏西亞警察局": "앰브로시아 경찰서",
        "安柏西亞跳蚤市場": "앰브로시아 벼룩시장",
        "安柏西亞農場": "앰브로시아 농장",
        "安柏西亞農場and安柏西亞穀物供應": "앰브로시아 농장 및 곡물 공급소",
        "安柏西亞酒行": "앰브로시아 주류점",
        "家之豪華公寓": "지아 고급 콘도",
        "寶劍三紋身": "트와 포냐 타투",
        "小古巴紀念品店": "리틀 쿠바 기념품점",
        "小拉斯蒂·威利斯狩獵用品": "러스티 윌리스 주니어 사냥용품점",
        "尖頂劇院": "스파이어 극장",
        "尖頭城堡": "콘 캐슬",
        "屋頂": "옥상",
        "屋顶": "옥상",
        "岩楓大街上的vortex and percy雜貨店": "시커모어 애비뉴 보텍스 앤 퍼시스 잡화점",
        "岩楓大街上的安柏西亞農場and安柏西亞穀物供應": "시커모어 애비뉴 앰브로시아 농장 및 곡물 공급소",
        "岩楓大街上的安柏西亞酒行": "시커모어 애비뉴 앰브로시아 주류점",
        "岩楓大街上的比夫槍行": "시커모어 애비뉴 비프스 총기 용품점",
        "岩楓大街上的滿飽珠": "시커모어 애비뉴 마블스",
        "岩楓大街上的羅拉酒吧": "시커모어 애비뉴 롤라스 칸티나",
        "岩脊區": "록리지",
        "島嶼之夢船舶租賃": "아일랜드 드림스 보트 대여점",
        "工業碼頭": "산업용 부두",
        "左舷小路上的大洋海灘的the haymarket": "포트사이드 레인 오션 비치 헤이마켓",
        "巧絲島嶼服飾": "니프티 스레즈 아일랜드 웨어",
        "巨人國際": "골리앗 글로벌",
        "巨人國際cement工廠": "골리앗 글로벌 시멘트 공장",
        "巨人國際生產場地": "골리앗 글로벌 생산 시설",
        "巨視界": "메가문도",
        "巴倫丁車道上的孔雀灣地鐵站": "바렌타인 드라이브 피콕 베이 지하철역",
        "巴克溪鄉村商店": "벅 크리크 컨트리 스토어",
        "巴洛街上的威望軍火": "발로 스트리트 프레스티지 총기점",
        "巴洛街上的銅臭": "발로 스트리트 에플루비아",
        "巴爾塞羅": "발세로",
        "巴納克爾小路上的撩人舊貨": "바너클 레인 앤티퀴티즈",
        "巴納克爾小路上的沃森灣警察局": "바너클 레인 왓슨 베이 경찰서",
        "巴納克爾小路上的羅莉·斯考特美容美髮": "바너클 레인 로리 스콧 헤어 앤 뷰티",
        "巴辛車道上的plus停車場": "베이슨 드라이브 플러스 파킹",
        "巴迪廢車": "버디스 자동차 폐차장",
        "市中心北地鐵站": "도심 북부 지하철역",
        "市中心地鐵站": "도심 지하철역",
        "市中心紋身公司": "다운타운 타투 회사",
        "市政金屬": "뮤니시펄 메탈스",
        "布什瓦克路上的日出房車營地": "부시왝 로드 선라이즈 RV 공원",
        "布萊恩碼頭船廠": "브라이언스 보트 정비소 및 마리나",
        "布魯克斯船廠": "브룩스 보트 정비소",
        "希克斯頓拖運": "힉스턴 운송",
        "希羅便利店": "제로 편의점",
        "希羅加油站": "제로 주유소",
        "希羅食品商店": "제로 푸드 마트",
        "帕爾默漁業": "파머 수산",
        "帕特森果園": "패터슨 과수원",
        "帥披": "슬링어",
        "庫爾特理髮店": "커츠 이발소",
        "康達提斯": "콘다티스",
        "廢棄工廠": "폐공장",
        "廢棄建築群": "방치된 건물들",
        "廣場島汽車旅館": "플라자 아일랜드 모텔",
        "弗州木蘭路上的paul fisher and sons海鮮店": "스위트베이 로드 폴 피셔 앤 선즈 해산물점",
        "弗州木蘭路上的the雷奧奈達brewing公司": "스위트베이 로드 리오나이다 양조 회사",
        "弗州木蘭路上的卡普里火車站": "스위트베이 로드 카프리 기차역",
        "弗州木蘭路上的吉姆小超市": "스위트베이 로드 짐스 미니마트",
        "弗州木蘭路上的廣場島汽車旅館": "스위트베이 로드 플라자 아일랜드 모텔",
        "弗州木蘭路上的永恆珍奇": "스위트베이 로드 타임리스 피큘리어스",
        "弗州木蘭路上的海濱銀行": "스위트베이 로드 쇼어프런트",
        "弗州木蘭路上的砰砰便利店": "스위트베이 로드 파퍼스 편의점",
        "弗州木蘭路上的鵜鶘谷游客中心": "스위트베이 로드 펠리컨 밸리 방문자 센터",
        "弗蘭克汽車護理": "프랭크스 오토케어",
        "弗蘭克華夫餅": "프랭크스 와플",
        "弗蘭克貨運": "프랭크스 화물 운송",
        "從32號路岔出的私人道路": "32번 도로 사유 도로 인근",
        "微微素食熟食與烘焙店": "비비스 비건 델리 및 베이커리",
        "微醺棕櫚沙灘酒吧": "팁시 팜스 비치 바",
        "德拉莫尔车道上的绿叶林克斯乡村具乐部与高尔夫球场": "델라모어 드라이브 리프 링크스 컨트리 클럽 및 골프장",
        "德拉莫爾車道上的綠葉林克斯鄉村俱樂部與高爾夫球場": "델라모어 드라이브 리프 링크스 컨트리 클럽 및 골프장",
        "德爾加多家庭實業": "델가도 앤 선즈",
        "德爾菲諾環道上的the shore夜店": "델피노 서클 더 쇼어 클럽",
        "德爾菲諾環道上的奧爾得尼喬氏三明治": "델피노 서클 올더니 조스",
        "德爾菲諾環道上的群島公寓": "델피노 서클 아키펠라고 아파트",
        "德爾菲諾環道上的蘇美爾": "델피노 서클 더 수메리안",
        "德爾菲諾環道上的雙子星大廈": "델피노 서클 제미니 타워",
        "德莫拉酒鋪dj stage": "보데가 데 모라 DJ 무대",
        "德莫拉酒鋪tiki酒吧": "보데가 데 모라 티키 바",
        "德魯瑟斯州立銀行": "드러더스 주립 은행",
        "快錢": "퀵 벅",
        "快錢發薪日貸款": "퀵 벅 페이데이 론",
        "悠游展廳": "갤리밴터 전시장",
        "惠斯勒車業": "휘슬러 모터스포츠",
        "惡魔雞雞": "포요 디아블로",
        "愛滿奇": "러브먼치",
        "愛知": "아이치",
        "愛知公寓露天健身房": "아이치 콘도 야외 체육관",
        "懷曼汽車廢品站": "와이먼스 자동차 폐차장",
        "戰術槍支專營店": "택티컬 아울렛 총기점",
        "戰車酒店": "채리엇 호텔",
        "手機國度": "셀폰 존",
        "托雷利麵包坊": "토레리 브레드",
        "折返點": "스위치백 포인트",
        "披薩到家": "홈슬라이스",
        "拉克斯·阿波羅高地": "럭스 아폴로 하이츠",
        "拉克斯·阿耳忒彌斯高地": "럭스 아르테미스 하이츠",
        "拉卡斯卡拉汽車旅館": "라 카스카라 모텔",
        "拉維拉車道上的飛鯨水上飛機探險旅遊": "라벨라 드라이브 플라잉 웨일 수상비행기 체험",
        "拉維萊特": "라 빌레트",
        "拉蒙雜貨店": "라몬스 식료품점",
        "拖網深深": "트롤스 딥",
        "指南針海事": "컴퍼스 마린",
        "挑這撿那": "디스 댓",
        "捷諾典當行": "제논스 전당포",
        "採石場": "채석장",
        "撒哈拉data center火車站": "사하라 데이터 센터 기차역",
        "撒哈拉體育場": "사하라 아레나",
        "撩人舊貨": "앤티퀴티즈",
        "斯雷特拖車公司": "슬레이터 견인 회사",
        "新碼頭廣場": "뉴 키 플라자",
        "新秀汽車旅館": "스탈릿 모텔",
        "斷橡牧場": "브로큰 오크 목장",
        "施洛特建設": "슐로트 건설",
        "旋風": "코일",
        "日出優質汽車": "선라이즈 프리미엄 오토",
        "日出房車營地": "선라이즈 RV 공원",
        "日落車道上的巧絲島嶼服飾": "선셋 드라이브 니프티 스레즈 아일랜드 웨어",
        "日落車道上的拖網深深": "선셋 드라이브 트롤스 딥",
        "日落車道上的月石精品店": "선셋 드라이브 문스톤 부티크",
        "日落車道上的美杜莎": "선셋 드라이브 라 메두사",
        "日落車道上的美杜莎音樂舞台": "선셋 드라이브 라 메두사 음악 무대",
        "日落車道上的蘭托礁島糖果坊": "선셋 드라이브 키 렌토 캔디",
        "日落車道上的蘭托礁島警察局": "선셋 드라이브 키 렌토 경찰서",
        "日落車道上的雷奧奈達蘭托礁島小超市": "선셋 드라이브 리오나이다 키 렌토 미니마트",
        "日落車道上的鯨驚奇": "선셋 드라이브 더 원더 웨일",
        "明鑽精切": "브릴리언트 컷츠",
        "易擇電子": "이지 일렉트로닉스",
        "晚寧沙地": "웨이닝 샌즈",
        "晚寧沙地的常青商場": "웨이닝 샌즈 에버그린 몰",
        "晚寧沙地警察局": "웨이닝 샌즈 경찰서",
        "最后已知位置": "마지막 확인 위치",
        "最后目击地点": "마지막 목격 지점",
        "最後已知位置": "마지막 확인 위치",
        "最後目擊地點": "마지막 목격 지점",
        "月石公路上的three needles recreation區域": "문스톤 고속도로 스리 니들스 휴양지",
        "月石公路上的漢克華夫餅": "문스톤 고속도로 행크스 와플",
        "月石公路上的農物來": "문스톤 고속도로 번치 농장",
        "木蘭路上的甜蜜泰勒農場": "매그놀리아 로드 스위트 테일러 농장",
        "朱庇特路上的索普探險地": "주피터 로드 소프 어드벤처스",
        "朱麗葉·特倫斯公寓": "줄리엣 테런스 아파트",
        "東凱莉郡": "켈리 카운티 동부",
        "東北14號街上的westview汽車公司": "북동 14번 스트리트 웨스트뷰 모터스",
        "東北14號街上的快錢": "북동 14번 스트리트 퀵 벅",
        "東北14號街上的灰質": "북동 14번 스트리트 그레이 매터",
        "東北14號街上的當品藏貨": "북동 14번 스트리트 폰 스태시",
        "東北14號街上的隆班銀行": "북동 14번 스트리트 LOM 은행",
        "東北15號街上的鮮萃咖啡": "북동 15번 스트리트 프레스코",
        "東北18號街上的slab": "북동 18번 스트리트 슬랩",
        "東北18號街上的箭頭加油站": "북동 18번 스트리트 애로우 주유소",
        "東北18號街上的諾拉": "북동 18번 스트리트 놀라",
        "東北1號大街上的法院地鐵站": "북동 1번 애비뉴 법원 지하철역",
        "東北1號大街上的罪惡城藝術中心地鐵站": "북동 1번 애비뉴 바이스 시티 예술 센터 지하철역",
        "東北1號街上的市中心北地鐵站": "북동 1번 스트리트 도심 북부 지하철역",
        "東北1號街上的郊區服飾": "북동 1번 스트리트 서브어반",
        "東北1號街上的鞋部落": "북동 1번 스트리트 위 해브 슈즈",
        "東北2號大街上的穿城區地鐵站": "북동 2번 애비뉴 크로스타운 지하철역",
        "東北2號街上的子午線公寓": "북동 2번 스트리트 메리디언 아파트",
        "東北2號街上的麵包師的烤架": "북동 2번 스트리트 더 베이커스 랙",
        "東北3號大街上的新阿瓦隆公寓": "북동 3번 애비뉴 뉴 아발론 아파트",
        "東北3號街上的盧克雷西婭律師事務所": "북동 3번 스트리트 루크레시아 법률 그룹",
        "東北3號街上的阿卡迪亞大廈": "북동 3번 스트리트 아르카디아 타워",
        "東北4號大街上的卡波電器": "북동 4번 애비뉴 카포 가전제품점",
        "東北4號大街上的奧齊烏斯酒店": "북동 4번 애비뉴 오지우스 호텔",
        "東北4號大街上的希羅加油站": "북동 4번 애비뉴 제로 주유소",
        "東北4號大街上的柯克伍德配送": "북동 4번 애비뉴 커크우드 유통",
        "東北4號大街上的紅心傑克": "북동 4번 애비뉴 잭 오브 하츠",
        "東北4號大街上的罪惡城典當": "북동 4번 애비뉴 바이스 시티 전당포",
        "東北5號大街上的24-7超市": "북동 5번 애비뉴 24-7 슈퍼마켓",
        "東北5號大街上的名流汽車進口商": "북동 5번 애비뉴 스테이터스 자동차 수입점",
        "東北5號大街上的大圍欄305": "북동 5번 애비뉴 스톡 305",
        "東北5號大街上的庭院酒吧": "북동 5번 애비뉴 안뜰 바",
        "東北5號大街上的罪惡膜範": "북동 5번 애비뉴 바이스 바이닐",
        "東北5號大街上的美眾乳齒象": "북동 5번 애비뉴 마스토돈 U.S.A",
        "東北6號大街上的旋風": "북동 6번 애비뉴 코일",
        "東北6號大街上的黑瑪瑙沙龍": "북동 6번 애비뉴 오닉스 미용실",
        "東北6號街上的瑙蒂克斯公寓": "북동 6번 스트리트 노티커스 콘도",
        "東北罪惡小巷上的隆班銀行": "북동 바이스 코트 LOM 은행",
        "東南1號大街上的市中心紋身公司": "남동 1번 애비뉴 다운타운 타투 회사",
        "東南3號街上的砰砰1號公寓": "남동 3번 스트리트 뱀1 콘도미니엄",
        "東南3號街上的里科·赫胥黎酒店": "남동 3번 스트리트 리코 헉슬리 호텔",
        "東南馬里亞納郡": "마리아나 카운티 남동부",
        "東巴克利車道上的維多利亞·李珠寶店": "동부 버클리 드라이브 빅토리아 리 귀금속점",
        "東巴克利車道上的美烘咖啡公司": "동부 버클리 드라이브 브루티풀 커피 회사",
        "東羅亞爾街上的火山咖啡公司": "이스트 로얄 볼케이노 커피 회사",
        "東羅亞爾街上的雷奧奈達高點": "이스트 로얄 리오나이다 포인트",
        "東魯莫科斯郡": "루먹스 카운티 동부",
        "松弛果汁工廠": "주스 루스 공장",
        "林蔭購物中心": "셰이디 그로브 몰",
        "果園大街上的超值天地": "오처드 애비뉴 바겐 월드",
        "果汁腦袋": "피스 헤즈",
        "柏樹劉易斯村": "엘우드 루이스 빌리지",
        "查菲爾德倉儲物流公司": "챗필드 보관 및 물류",
        "栗子車道上的磨坊站雷達基地": "체스트넛 드라이브 밀 스테이션 레이더 기지",
        "栗子車道上的米爾波特火車站": "체스트넛 드라이브 밀포트 기차역",
        "格倫伍德大街上的june進出口公司": "글렌우드 애비뉴 준 수출입 회사",
        "格倫伍德大街上的快感歌舞": "글렌우드 애비뉴 딜라이츠 카바레",
        "格倫伍德大街上的自由紋身": "글렌우드 애비뉴 프리덤 타투",
        "格里塞特大街上的哈姆雷特廢品": "그리제트 애비뉴 햄릿 폐품 처리장",
        "格里塞特大街上的哈姆雷特舊衣店": "그리제트 애비뉴 햄릿 중고품점",
        "格里塞特大街上的好噠倉儲批發": "그리제트 애비뉴 라이토 캐시 앤 캐리",
        "格里塞特大街上的環球石油加油站": "그리제트 애비뉴 글로브 오일 주유소",
        "格里森汽車旅館": "그레이슨 모텔",
        "格里芬靶場": "그리핀 사격장",
        "格雷倉庫": "그레이 보관소",
        "格雷絲大街上的好好造型": "그레이스 애비뉴 어 베터 유",
        "格雷絲大街上的明鑽精切": "그레이스 애비뉴 브릴리언트 컷츠",
        "格雷絲大街上的貝爾鎮商場": "그레이스 애비뉴 벨빌 상가",
        "桃棕櫚車道上的蘭托礁島canoes and kayaks": "피치 팜 드라이브 키 렌토 카누 및 카약",
        "桥上": "다리 위",
        "桥下": "다리 아래",
        "棕櫚皇后大街上的shoreman shipbuilding and船塢": "퀸 팜 애비뉴 쇼어맨 조선소 및 보트 야드",
        "棕櫚皇后大街上的希羅加油站": "퀸 팜 애비뉴 제로 주유소",
        "棕櫚皇后大街上的福巴紋身": "퀸 팜 애비뉴 푸바 타투",
        "棕櫚皇后大街上的雞客提基酒吧": "퀸 팜 애비뉴 치키스 티키 바",
        "棕櫚酒行": "팔미스 주류점",
        "森林磨坊路上的惡魔雞雞": "포레스트 밀 로드 포요 디아블로",
        "椋鳥隊長理髮店": "캡틴 스탈링스 이발소",
        "極速探查": "퀵스코프",
        "極限大廈": "리밋 타워",
        "樺樹街上的群鐵建築用品": "버치 스트리트 아이언스 건축자재점",
        "橋上": "다리 위",
        "橋下": "다리 아래",
        "櫻桃風暴": "더 체리 파퍼",
        "歐米加公園大道上的希羅加油站": "오메가 파크웨이 제로 주유소",
        "殘墨紋身公司": "잉컴플리트 타투",
        "殺戮情報補給": "킬텔리전스 보급품점",
        "比利家蘭托礁島禮品店": "빌리스 키 렌토 기념품점",
        "比夫槍行": "비프스 총기 용품점",
        "水庫街上的甜心派咖啡廳": "레저보어 스트리트 더 스위티 파이 카페",
        "水庫街上的血甜心紋身": "레저보어 스트리트 블러드 슈거 타투",
        "水庫街上的里奇輪胎公司": "레저보어 스트리트 리키스 타이어 회사",
        "水龜路上的lou's bait and bits": "테라핀 로드 루스 낚시 미끼 및 용품점",
        "永恆公寓": "이터니티 아파트",
        "永恆珍奇": "타임리스 피큘리어스",
        "沃克斯曼島": "왁스먼 섬",
        "沃森灣": "왓슨 베이",
        "沃森灣紋身": "왓슨 베이 타투",
        "沃森灣警察局": "왓슨 베이 경찰서",
        "沃森載具租賃": "왓슨 렌털 차량 대여점",
        "沙灘濱海路上的滿潮酒店": "쇼어비치 로드 하이 타이드 호텔",
        "河灣路上的safe hands commercial倉儲": "리버벤드 로드 세이프 핸즈 상업용 보관소",
        "河灣路上的希克斯頓拖運": "리버벤드 로드 힉스턴 운송",
        "河畔瓦爾德瑪": "발데마르 온 더 리버",
        "沿海水路補給": "워터웨이 해안 용품점",
        "法碧奧拉中性沙龍": "파비올라스 남녀 공용 미용실",
        "法院地鐵站": "법원 지하철역",
        "波南薩": "보난자",
        "波南薩的卡特礦業公司": "보난자 카터 광산 회사",
        "洋聲路上的考特蘭德公園網球中心": "오션 사운드 로드 코틀랜드 파크 테니스 단지",
        "活力萌寵獸醫所": "펫 펩 동물병원",
        "海員公路上的辣媽咖啡廳": "매리너스 고속도로 맘마 시타스",
        "海尔斯山乡村具乐部": "헤일스산 컨트리 클럽",
        "海岸紀念品": "코스털 기념품점",
        "海岸線公園地鐵站": "쇼어라인 공원 지하철역",
        "海岸線市場": "쇼어라인 마켓",
        "海岸線車道上的baller world": "쇼어라인 드라이브 볼러 월드",
        "海岸線車道上的全閃耀": "쇼어라인 드라이브 올 댓 글리터스",
        "海岸線車道上的奧爾得尼喬氏三明治": "쇼어라인 드라이브 올더니 조스",
        "海岸線車道上的孔雀珠寶": "쇼어라인 드라이브 피콕",
        "海岸線車道上的托雷利麵包坊": "쇼어라인 드라이브 토레리 브레드",
        "海岸線車道上的海岸線市場": "쇼어라인 드라이브 쇼어라인 마켓",
        "海濱大街上的dream style": "쇼어프런트 애비뉴 드림 스타일",
        "海濱大街上的plus停車場": "쇼어프런트 애비뉴 플러스 파킹",
        "海濱大街上的吃透！": "쇼어프런트 애비뉴 치도",
        "海濱大街上的大洋海灘sixth and harper": "쇼어프런트 애비뉴 오션 비치 식스 앤 하퍼",
        "海濱大街上的梅扎塞加意式咖啡": "쇼어프런트 애비뉴 메차세가 에스프레소",
        "海濱大街上的罪惡海灘警察總部": "쇼어프런트 애비뉴 바이스 비치 경찰 본부",
        "海濱大街上的罪惡黑墨紋身": "쇼어프런트 애비뉴 바이스 잉크 타투",
        "海濱大街上的聽覺專家": "쇼어프런트 애비뉴 오럴 엑스퍼트",
        "海濱大街上的鞋部落": "쇼어프런트 애비뉴 위 해브 슈즈",
        "海濱銀行": "쇼어프런트",
        "海濱銀行總部": "쇼어프런트 본사",
        "海灘有請": "비치 플리즈",
        "海灘玫瑰公寓": "비치 로즈 아파트",
        "海灣碼頭公寓": "독 오브 더 베이 콘도",
        "海灣街上的罪惡城港d、e碼頭": "걸프 스트리트 바이스 시티 항구 D·E 터미널",
        "海灣街上的罪惡城港辦公樓": "걸프 스트리트 바이스 시티 항구 사무동",
        "海爾斯山鄉村俱樂部": "헤일스산 컨트리 클럽",
        "海牛汽車旅館": "매너티 모텔",
        "海牛體育場地鐵站": "매너티스 경기장 지하철역",
        "海豚車道上的new wave customs and維修": "돌핀 드라이브 뉴 웨이브 커스텀 및 정비소",
        "海豚車道上的島嶼之夢船舶租賃": "돌핀 드라이브 아일랜드 드림스 보트 대여점",
        "海鈴大街上的尖頭城堡": "시벨 애비뉴 콘 캐슬",
        "海鈴大街上的巨人國際": "시벨 애비뉴 골리앗 글로벌",
        "海鈴大街上的希羅加油站": "시벨 애비뉴 제로 주유소",
        "海鈴大街上的櫻桃風暴": "시벨 애비뉴 더 체리 파퍼",
        "海鈴大街上的沃森載具租賃": "시벨 애비뉴 왓슨 렌털 차량 대여점",
        "海鈴大街上的環球石油加油站": "시벨 애비뉴 글로브 오일 주유소",
        "海鈴大街上的空中游廊汽車旅館": "시벨 애비뉴 스카이 베란다 모텔",
        "海鈴大街上的罪惡戴爾郡供水與污水處理廠": "시벨 애비뉴 바이스데일 상하수도 처리장",
        "深淵礁島州立公園": "아비스모 키 주립공원",
        "港口礁島環路上的罪惡戴爾郡污水處理廠": "하버 키 루프 바이스데일 폐수 처리장",
        "港聲車道上的南岸塔": "하버 사운드 드라이브 사우스 쇼어 타워",
        "港聲車道上的撒哈拉": "하버 사운드 드라이브 사하라",
        "港聲車道上的海灣碼頭公寓": "하버 사운드 드라이브 독 오브 더 베이 콘도",
        "港聲車道上的行政區": "하버 사운드 드라이브 더 버러",
        "游戲部落": "게임 호드",
        "湯普森大街上的acpc": "톰슨 애비뉴 ACPC",
        "湯普森大街上的casa de empeno": "톰슨 애비뉴 카사 데 엠페뇨",
        "湯普森大街上的hot panda": "톰슨 애비뉴 핫 판다",
        "湯普森大街上的l.t.d.加油站": "톰슨 애비뉴 L.T.D. 주유소",
        "湯普森大街上的一站酒行": "톰슨 애비뉴 원 스톱 주류점",
        "湯普森大街上的全福銀行": "톰슨 애비뉴 플리카",
        "湯普森大街上的哈努多卷餅": "톰슨 애비뉴 타코 호누도",
        "湯普森大街上的大洋海灘酒行": "톰슨 애비뉴 오션 비치 주류점",
        "湯普森大街上的安娜貝爾酒店與套房": "톰슨 애비뉴 애너벨 호텔 앤 스위트",
        "湯普森大街上的披薩到家": "톰슨 애비뉴 홈슬라이스",
        "湯普森大街上的挑這撿那": "톰슨 애비뉴 디스 댓",
        "湯普森大街上的洛可可·瑞奇": "톰슨 애비뉴 로코코 리치",
        "湯普森大街上的海濱銀行": "톰슨 애비뉴 쇼어프런트",
        "湯普森大街上的禮品夠夠": "톰슨 애비뉴 기프트 어 고고",
        "湯普森大街上的繭足": "톰슨 애비뉴 캘러스",
        "湯普森大街上的翡翠酒店": "톰슨 애비뉴 더 에메랄드",
        "湯普森大街上的蟹蟹媽媽！": "톰슨 애비뉴 크로 마마",
        "湯普森大街上的軟木塞酒行": "톰슨 애비뉴 코크드 와인 뱅크",
        "湯普森大街上的達陣區": "톰슨 애비뉴 엔드존",
        "湯普森大街上的郁馬卷餅": "톰슨 애비뉴 유마 타코",
        "湯普森大街上的長廊餐吧": "톰슨 애비뉴 프롬나드 비스트로",
        "湯普森大街上的阿爾法運動": "톰슨 애비뉴 알파 스포츠",
        "湯普森大街上的隆班銀行": "톰슨 애비뉴 LOM 은행",
        "滿潮酒店": "하이 타이드 호텔",
        "滿飽珠": "마블스",
        "漢克華夫餅": "행크스 와플",
        "漢密爾頓酒店": "해밀턴 호텔",
        "潛水用品": "다이빙 용품점",
        "潮鴿公寓": "네오 팔로마 아파트",
        "澤克玩意": "지크스 전자기기점",
        "濕人灣的島嶼": "웻맨 베이 섬들",
        "濱海車道上的大洋海灘的哈瑟韋公寓": "쇼어 드라이브 오션 비치 해서웨이 아파트",
        "濱海車道上的奧卡拉豪庭": "쇼어 드라이브 오칼라 코트",
        "濱海車道上的奶大王": "쇼어 드라이브 밀크 킹",
        "濱海車道上的尚活酒店": "쇼어 드라이브 더 하이 라이프 호텔",
        "濱海車道上的海景酒店": "쇼어 드라이브 오션 뷰 호텔",
        "濱海車道上的牡蠣岬加油站": "쇼어 드라이브 오이스터 포인트 주유소",
        "濱海車道上的肌肉沙灘": "쇼어 드라이브 머슬 샌즈",
        "濱海車道上的蘇美爾": "쇼어 드라이브 더 수메리안",
        "灌籃酒吧": "덩크스 바",
        "灣景大街上的凡人之圈紋身店": "베이뷰 애비뉴 모털 코일스 타투",
        "灣點路盡頭的住宅": "베이포인트 로드 끝에 있는 주택",
        "火力傾銷": "빅 샷츠",
        "火烈鳥公園路上的watkins公園": "플라밍고 파크웨이 왓킨스 공원",
        "火烈鳥公園路上的如沙歲月輔助生活養老院": "플라밍고 파크웨이 샌즈 오브 타임 생활 지원 시설",
        "灰質": "그레이 매터",
        "烈火槍行": "배러지 총기 용품점",
        "烘小點": "로스 보요스",
        "無疆國家銀行": "신프론테라 국립은행",
        "無線電塔": "라디오 송신탑",
        "無限大廈": "인피니티 타워",
        "煤塢公司": "독 콜 회사",
        "熱力滑移卡丁車場": "핫 스키즈 고카트장",
        "熱霧": "트로픽 헤이즈",
        "燈塔環道上的gibson兄弟合作銀行": "비컨 서클 깁슨 형제 협동 은행",
        "燈塔環道上的克萊爾造型": "비컨 서클 헤어 바이 클레어",
        "燈塔環道上的諾拉": "비컨 서클 놀라",
        "爆蓋": "파핀 캡스",
        "牙買加象牙塔": "더 자메이카 아이보리 타워스",
        "牛肝菌街上的哈姆雷特工業倉儲": "페니 번 스트리트 햄릿 산업용 창고",
        "牛肝菌街上的警方扣押車輛停車場": "페니 번 스트리트 경찰 압류 차량 보관소",
        "牡蠣岬加油站": "오이스터 포인트 주유소",
        "牧人燒": "러슬러스 그릴",
        "特科斯塔tides酒店與水療館": "테퀘스타 타이즈 호텔 앤 스파",
        "特科斯塔北地鐵站": "테퀘스타 북부 지하철역",
        "特科斯塔地鐵站": "테퀘스타 지하철역",
        "特羅曼超市": "트롯먼스 슈퍼마켓",
        "狗兄弟紋身工作室": "도그하우스 타투 스튜디오",
        "獾子數據中心": "배저 데이터 센터",
        "珊瑚大街上的希羅加油站": "코럴 애비뉴 제로 주유소",
        "珊瑚大街上的希羅食品商店": "코럴 애비뉴 제로 푸드 마트",
        "珊瑚大街上的果汁腦袋": "코럴 애비뉴 피스 헤즈",
        "珊瑚大街上的羅恩加油站": "코럴 애비뉴 론 주유소",
        "珊瑚大街上的電光獠牙紋身": "코럴 애비뉴 일렉트릭 팽 타투",
        "珍珠區": "라 페를",
        "珍珠區投幣洗衣房": "라 페를 코인 세탁소",
        "珍珠屋髮廊": "펄 하우스 미용실",
        "理查德倍邦州立公園": "리처드 베어본 주립공원",
        "理查森狩獵用品": "리처드슨 사냥용품점",
        "理查森珠寶鑽石": "리처드슨 귀금속 및 다이아몬드",
        "瑟夫賽德車道上的蘭托礁島特產店": "서프사이드 드라이브 키 렌토 카후나",
        "環球石油": "글로브 오일",
        "環球石油fuel倉庫": "글로브 오일 연료 저장소",
        "環球石油鵜鶘谷頁岩開採壓裂設施": "글로브 오일 펠리컨 밸리 셰일 채굴 시설",
        "環礁": "더 아톨",
        "甜心派咖啡廳": "더 스위티 파이 카페",
        "甜蜜泰勒農場": "스위트 테일러 농장",
        "當品藏貨": "폰 스태시",
        "發現街上的24-7便利店": "디스커버리 스트리트 24-7 편의점",
        "發現街上的希羅加油站": "디스커버리 스트리트 제로 주유소",
        "發薪日貸款店": "급여일 대출점",
        "白沙珠寶典當店": "화이트 샌드 귀금속 전당포",
        "百輪炸街改裝": "라이드아웃 커스텀",
        "皮徹路上的惡魔雞雞": "피처 로드 포요 디아블로",
        "皮特披薩": "피자 피트",
        "盧克雷西婭律師事務所": "루크레시아 법률 그룹",
        "盧奇亞諾": "루치아노스",
        "石山鋸木廠": "스톤 힐스 제재소",
        "石斑魚小路上的蘭托礁島車行": "그루퍼 레인 키 렌토 자동차 정비소",
        "砰砰1號公寓": "뱀1 콘도미니엄",
        "破竹體育": "포디엄 스포츠",
        "磨坊站雷達基地": "밀 스테이션 레이더 기지",
        "福巴紋身": "푸바 타투",
        "福爾圖那街上的梅扎塞加意式咖啡": "포르투나 스트리트 메차세가 에스프레소",
        "福食市場": "블레스드 식료품점",
        "禮品夠夠": "기프트 어 고고",
        "科技高點": "테크 포인트",
        "科瓦喬比咖啡廳與酒吧": "코와초비 카페 앤 바",
        "科瓦喬比酒店": "코와초비 호텔",
        "科科大道上的康達提斯": "코코 대로 콘다티스",
        "科科大道上的拉克斯·阿波羅高地": "코코 대로 럭스 아폴로 하이츠",
        "科科大道上的拉克斯·阿耳忒彌斯高地": "코코 대로 럭스 아르테미스 하이츠",
        "科科大道上的盧奇亞諾": "코코 대로 루치아노스",
        "空中游廊汽車旅館": "스카이 베란다 모텔",
        "穿城區": "크로스타운",
        "穿城區地鐵站": "크로스타운 지하철역",
        "穿城區快剪": "크로스타운 컷츠",
        "穿心紋身": "크로스 마이 하트 타투",
        "第一腳尖": "퍼스트 포인트",
        "箭頭加油站": "애로우 주유소",
        "簡聲": "심플리 사운드",
        "米爾波特": "밀포트",
        "米爾波特火車站": "밀포트 기차역",
        "米里瑪車道上的baptiste食品倉庫": "미리마르 드라이브 밥티스트 식료품 창고",
        "米里瑪車道上的壯膽酒行": "미리마르 드라이브 더치 커리지",
        "米里瑪車道上的穿城區快剪": "미리마르 드라이브 크로스타운 컷츠",
        "米里瑪車道上的都市傳奇": "미리마르 드라이브 어반 레전즈",
        "米里瑪車道上的阿琳舊貨店": "미리마르 드라이브 알린스 중고품점",
        "紅心傑克": "잭 오브 하츠",
        "紅杉劇院": "세쿼이아 극장",
        "紅棕櫚公寓": "크림슨 팜스 콘도",
        "紅海龜路上的sloppy molly船塢牡蠣店": "로거헤드 로드 슬로피 몰리스 부두 굴 요리점",
        "紅海龜路上的希羅加油站": "로거헤드 로드 제로 주유소",
        "索普探險地": "소프 어드벤처스",
        "索爾變速專家": "솔스 변속기 전문점",
        "綠葉林克斯": "리프 링크스",
        "綠葉林克斯鄉村俱樂部": "리프 링크스 컨트리 클럽",
        "綠葉林克斯鄉村俱樂部與高爾夫球場": "리프 링크스 컨트리 클럽 및 골프장",
        "維克托汽車護理": "빅터스 자동차 정비소",
        "維多利亞·李珠寶店": "빅토리아 리 귀금속점",
        "維奧拉街上的吃得飽漢堡": "비올라 스트리트 버거 샷",
        "維奧拉街上的墳場紋身": "비올라 스트리트 본야드 타투",
        "維拉羅塔車道上的加油站": "벨라 로타 드라이브 주유소",
        "維拉羅塔車道上的活力萌寵獸醫所": "벨라 로타 드라이브 펫 펩 동물병원",
        "維洛菲諾車道上的傍灣區閣樓公寓": "벨로 피노 드라이브 베이사이드 로프트 콘도",
        "維洛菲諾車道上的傑克叔叔酒行": "벨로 피노 드라이브 엉클 잭스 주류점",
        "維納斯健身房": "비너스 피트니스",
        "維薩爾海事": "버설 마린",
        "綾香珠寶": "아요카 보석상",
        "繁榮街上的貝爾鎮警察局": "프로스페리티 스트리트 벨빌 경찰서",
        "繁縷街上的breeze鋪路工程": "칙위드 스트리트 브리즈 포장 공사",
        "繁縷街上的powell's construction and lumber用品供應": "칙위드 스트리트 파월스 건축 및 목재 용품점",
        "繭足": "캘러스",
        "绿叶林克斯乡村具乐部": "리프 링크스 컨트리 클럽",
        "绿叶林克斯乡村具乐部与高尔夫球场": "리프 링크스 컨트리 클럽 및 골프장",
        "罪惡城gun and典當": "바이스 시티 총포 및 전당포",
        "罪惡城international機場": "바이스 시티 국제공항",
        "罪惡城manatees全福銀行field體育場": "바이스 시티 매너티스 플리카 필드 경기장",
        "罪惡城metro lic辦公室": "바이스 시티 지하철 LIC 사무소",
        "罪惡城典當": "바이스 시티 전당포",
        "罪惡城國際機場": "바이스 시티 국제공항",
        "罪惡城市政廳": "바이스 시티 시청",
        "罪惡城市民中心": "바이스 시민 센터",
        "罪惡城機場中央區地鐵站": "바이스 시티 공항 중앙 지하철역",
        "罪惡城機場村地鐵站": "바이스 시티 공항 빌리지 지하철역",
        "罪惡城海洋館": "바이스 시티 해양수족관",
        "罪惡城消防救援站09號": "바이스 시 소방구조대 09번 센터",
        "罪惡城港": "바이스 시티 항구",
        "罪惡城港d、e碼頭": "바이스 시티 항구 D·E 터미널",
        "罪惡城港辦公樓": "바이스 시티 항구 사무동",
        "罪惡城船舶存放與維護設施維修車庫": "바이스 시티 선박 보관 및 정비 시설 수리 차고",
        "罪惡城藝術中心": "바이스 시티 예술 센터",
        "罪惡城藝術中心地鐵站": "바이스 시티 예술 센터 지하철역",
        "罪惡城警察局": "바이스 시티 경찰서",
        "罪惡城賭場": "바이스 시티 카지노",
        "罪惡城軍火": "바이스 시티 총포상",
        "罪惡城醫院": "바이스 시티 병원",
        "罪惡戴爾郡": "바이스데일 카운티",
        "罪惡戴爾郡police port authority": "바이스데일 경찰 항만청",
        "罪惡戴爾郡供水與污水處理廠": "바이스데일 상하수도 처리장",
        "罪惡戴爾郡供水與污水處理部門": "바이스데일 상하수도국",
        "罪惡戴爾郡水污染控制廠": "바이스데일 수질오염 처리 시설",
        "罪惡戴爾郡污水處理廠": "바이스데일 폐수 처리장",
        "罪惡戴爾郡消防救援站35號": "바이스데일 카운티 35번 소방 구조대",
        "罪惡戴爾郡警察局": "바이스데일 경찰서",
        "罪惡海灘": "바이스 비치",
        "罪惡海灘警察局": "바이스 비치 경찰서",
        "罪惡海灘警察總部": "바이스 비치 경찰 본부",
        "罪惡膜範": "바이스 바이닐",
        "罪惡黑墨紋身": "바이스 잉크 타투",
        "羅布斯塔咖啡屋": "로부스타 커피 하우스",
        "羅恩加油站": "론 주유소",
        "羅拉酒吧": "롤라스 칸티나",
        "羅瓦爾珠寶行": "로발 주얼리",
        "羅莉·斯考特美容美髮": "로리 스콧 헤어 앤 뷰티",
        "羅西塔古巴咖啡廳": "로시타스 쿠바 카페",
        "羅賓森烘焙": "로빈슨스 베이커리",
        "美國70號公路上的安柏西亞畜牧農場": "미국 국도 70호선 앰브로시아 가축 농장",
        "美國9號公路上的大佬保齡球": "미국 국도 9호선 킹핀 볼링장",
        "美國國家郵政服務": "미국 우편 서비스",
        "美景車道上的24-7": "페어뷰 드라이브 24-7",
        "美杜莎音樂舞台": "라 메두사 음악 무대",
        "美洲蒲葵大街上的lpl變電站": "팔메토 애비뉴 LPL 변전소",
        "美洲蒲葵大街上的valenten古巴餐廳": "팔메토 애비뉴 발렌텐스 쿠바 요리 전문점",
        "美洲蒲葵大街上的佩頓報廢場中心": "팔메토 애비뉴 페이튼스 폐품 처리장",
        "美洲蒲葵大街上的希羅便利店": "팔메토 애비뉴 제로 편의점",
        "美洲蒲葵大街上的希羅加油站": "팔메토 애비뉴 제로 주유소",
        "美洲蒲葵大街上的庫爾特理髮店": "팔메토 애비뉴 커츠 이발소",
        "美洲蒲葵大街上的火力傾銷": "팔메토 애비뉴 빅 샷츠",
        "美洲蒲葵大街上的箭頭加油站": "팔메토 애비뉴 애로우 주유소",
        "美洲蒲葵大街上的薪線貸款（24-7）": "팔메토 애비뉴 페이라인 론스 24-7",
        "美眾乳齒象": "마스토돈 U.S.A",
        "群島公寓": "아키펠라고 아파트",
        "群鐵建築用品": "아이언스 건축자재점",
        "翡翠泉牧場": "에메랄드 스프링스 목장",
        "翡翠泉車道上的翡翠泉鄉村商店": "에메랄드 스프링스 드라이브 에메랄드 스프링스 컨트리 스토어",
        "翡翠泉鄉村商店": "에메랄드 스프링스 컨트리 스토어",
        "考爾德之家": "칼더 하우스",
        "考特蘭德公園網球中心": "코틀랜드 파크 테니스 단지",
        "聖地亞哥大街上的罪惡城gun and典當": "산티아고 애비뉴 바이스 시티 총포 및 전당포",
        "聯合糖晶工廠": "얼라이드 크리스털 공장",
        "聯合糖晶精煉廠": "얼라이드 크리스털 정제소",
        "聯合糖晶糖廠": "얼라이드 크리스털 제당 공장",
        "聯合路上的圖羅德混凝土公司": "유니언 로드 튜로 블록 회사",
        "聯合路上的雷奧奈達industrial服務": "유니언 로드 리오나이다 산업 서비스",
        "聽覺專家": "오럴 엑스퍼트",
        "肌肉沙灘": "머슬 샌즈",
        "胖鴿餐廳": "라스 팔로마스 식당",
        "臨港大街上的小巷": "하버사이드 애비뉴 골목",
        "臨港大街上的托雷利麵包坊": "하버사이드 애비뉴 토레리 브레드",
        "臨港大街上的披薩到家": "하버사이드 애비뉴 홈슬라이스",
        "臨港大街上的海事法院": "하버사이드 애비뉴 매리타임 코트",
        "臨港大街上的海灘玫瑰公寓": "하버사이드 애비뉴 비치 로즈 아파트",
        "臨港大街上的第一腳尖": "하버사이드 애비뉴 퍼스트 포인트",
        "臨港大街上的諾蘭中心停車場": "하버사이드 애비뉴 놀런 센터 주차장",
        "臨港大街上的隆班銀行": "하버사이드 애비뉴 LOM 은행",
        "自由紋身": "프리덤 타투",
        "至強電子": "임파워드 전자제품점",
        "舊堡路上的大草澤游客中心": "올드 포트 로드 그래스리버스 방문자 센터",
        "舊廊雪茄": "올드 스토기스",
        "艾弗里典當": "에이버리 전당포",
        "艾米利歐汽車中心": "에밀리오스 자동차 센터",
        "艾米利歐汽車中心食品商店": "에밀리오스 자동차 센터 식료품점",
        "芬尼斯特廣場": "페네스트라 플라자",
        "芬恩小餐館與魚餌": "핀스 식당 및 낚시 미끼점",
        "花園銀行": "메이즈 은행",
        "草鈎紋身": "그래스훅 타투",
        "華盛頓海灘": "워싱턴 비치",
        "菲爾武裝國度": "필스 아뮤네이션",
        "菲茨傑拉德": "더 피츠제럴드",
        "葛洛麗亞納礁島": "글로리아나 키",
        "葡萄園車道上的dolly and darrell zimmermann停車場": "빈야드 드라이브 돌리 앤 대럴 짐머만 주차장",
        "葡萄園車道上的卡歷博手錶與珠寶": "빈야드 드라이브 캘리버 시계 및 보석점",
        "葡萄園車道上的舊廊雪茄": "빈야드 드라이브 올드 스토기스",
        "葡萄街與大西洋大街之間的車庫": "그레이프 스트리트와 애틀랜틱 애비뉴 사이 차고",
        "蒙大拿維德公寓": "몬타나 베르데 아파트",
        "蓋爾霍恩大街上的cash flow發薪日貸款": "겔혼 애비뉴 캐시 플로 페이데이 론",
        "蓋爾霍恩大街上的traders union industrial用品": "겔혼 애비뉴 트레이더스 유니언 산업용품점",
        "蓋爾霍恩大街上的布魯克斯船廠": "겔혼 애비뉴 브룩스 보트 정비소",
        "蓋爾霍恩大街上的拉卡斯卡拉汽車旅館": "겔혼 애비뉴 라 카스카라 모텔",
        "蓋爾霍恩大街上的蓋爾霍恩戶外": "겔혼 애비뉴 겔혼 아웃피터스",
        "蓋爾霍恩大街旁的住宅": "겔혼 애비뉴 주택 인근",
        "蓋爾霍恩戶外": "겔혼 아웃피터스",
        "蓋爾霍恩港": "포트 겔혼",
        "蓋爾霍恩港的火車站": "포트 겔혼 기차역",
        "蓋爾霍恩港警察局": "포트 겔혼 경찰서",
        "蓋爾霍恩游藝集市": "겔혼 유원지",
        "蓋爾霍恩賽車公園": "겔혼 모터스포츠 공원",
        "薩布羅薩湖": "라 바카 사브로사",
        "薩拉中性沙龍": "사라스 남녀 공용 미용실",
        "薩爾頓": "솔턴",
        "薩菲亞餐廳": "사피아 레스토랑",
        "薩雷娜平價商店": "사레나스 할인점",
        "薪線貸款（24-7）": "페이라인 론스 24-7",
        "藍寶石酒店": "호텔 사파이어",
        "藍莊": "블루 햄릿",
        "蘇美爾": "더 수메리안",
        "蘭戈斯塔街上的烈火槍行": "랑고스타 스트리트 배러지 총기 용품점",
        "蘭托礁島canoes and kayaks": "키 렌토 카누 및 카약",
        "蘭托礁島特產店": "키 렌토 카후나",
        "蘭托礁島糖果坊": "키 렌토 캔디",
        "蘭托礁島警察局": "키 렌토 경찰서",
        "蘭托礁島車行": "키 렌토 자동차 정비소",
        "蜚語車道上的chuck's tackle and shot": "스커틀벗 드라이브 척스 낚시 및 사격용품점",
        "蜚語車道上的墨水人魚": "스커틀벗 드라이브 더 잉크드 머메이드",
        "蜚語車道上的關鍵線粉刷匠": "스커틀벗 드라이브 키라인 페인팅",
        "蝦省錢": "쉬림프 앤 세이브",
        "蟬大街上的hamlet community藥店": "시케이다 애비뉴 햄릿 지역 약국",
        "蟬大街上的hamlet traders當鋪": "시케이다 애비뉴 햄릿 트레이더스 전당포",
        "蟬大街上的l.t.d.加油站": "시케이다 애비뉴 L.T.D. 주유소",
        "蟬大街上的mariana餐廳": "시케이다 애비뉴 마리아나스 카페테리아",
        "蟬大街上的卓越廣場": "시케이다 애비뉴 엑셀시어 플라자",
        "蟬大街上的哈姆雷特典當行": "시케이다 애비뉴 햄릿 전당포",
        "蟬大街上的哈姆雷特懲教所": "시케이다 애비뉴 햄릿 교정시설",
        "蟬大街上的威皮": "시케이다 애비뉴 바피드",
        "蟬大街上的拉蒙雜貨店": "시케이다 애비뉴 라몬스 식료품점",
        "蟬大街上的榛林苗圃": "시케이다 애비뉴 헤이즐우드 묘목장",
        "蟬大街上的澤克玩意": "시케이다 애비뉴 지크스 전자기기점",
        "蟬大街上的紅杉劇院": "시케이다 애비뉴 세쿼이아 극장",
        "蟬大街上的薩拉中性沙龍": "시케이다 애비뉴 사라스 남녀 공용 미용실",
        "蟬大街上的馬克西莫燒烤": "시케이다 애비뉴 막시모 그릴",
        "蟹蟹媽媽！": "크로 마마",
        "血寨之聲錄音室": "사운드 포 사운드 녹음 스튜디오",
        "血甜心紋身": "블러드 슈거 타투",
        "行政區": "더 버러",
        "西凱莉郡": "켈리 카운티 서부",
        "西北10號大街上、西北12號街與西北13號街之間的住宅": "북서 10번 애비뉴 북서 12번 스트리트와 북서 13번 스트리트 사이 주택",
        "西北10號大街上的發薪日貸款店": "북서 10번 애비뉴 급여일 대출점",
        "西北11號小街上的寶劍三紋身": "북서 11번 플레이스 트와 포냐 타투",
        "西北11號小街上的捷諾典當行": "북서 11번 플레이스 제논스 전당포",
        "西北11號街上的ziggy's auto鈑金維修店": "북서 11번 스트리트 지기스 자동차 차체 정비소",
        "西北11號街上的棕櫚酒行": "북서 11번 스트리트 팔미스 주류점",
        "西北12號街上的吉歐迪餐廳": "북서 12번 스트리트 주디스 식당",
        "西北12號街上的海螺王": "북서 12번 스트리트 콩크 킹",
        "西北12號街上的箭頭加油站": "북서 12번 스트리트 애로우 주유소",
        "西北13號街上的扎克酒行": "북서 13번 스트리트 잭스 주류점",
        "西北15號大街上的ride and glide": "북서 15번 애비뉴 라이드 앤 글라이드",
        "西北15號大街上的天堂出租車": "북서 15번 애비뉴 파라다이스 택시",
        "西北15號街上的cooper and sons航運": "북서 15번 스트리트 쿠퍼 앤 선즈 해운",
        "西北15號街上的sawyer's diving and廢物回收": "북서 15번 스트리트 소이어스 잠수 및 인양",
        "西北16號大街上的罪惡城機場中央區地鐵站": "북서 16번 애비뉴 바이스 시티 공항 중앙 지하철역",
        "西北16號街上的sauerbrey's plumbing服務與配件": "북서 16번 스트리트 사워브리스 배관 서비스 및 부품",
        "西北17號大街上的希羅食品商店": "북서 17번 애비뉴 제로 푸드 마트",
        "西北17號街上的keep safe工業倉儲": "북서 17번 스트리트 킵 세이프 산업용 창고",
        "西北17號街上的levelheaded machining公司": "북서 17번 스트리트 레벨헤디드 기계 가공 회사",
        "西北17號街上的vc customs": "북서 17번 스트리트 VC 커스텀",
        "西北17號街上的傑克遜軍火—武裝國度": "북서 17번 스트리트 잭슨 총포상 - 아뮤네이션",
        "西北17號街上的奧洛夫物流": "북서 17번 스트리트 오를로프 물류",
        "西北17號街上的德爾加多家庭實業": "북서 17번 스트리트 델가도 앤 선즈",
        "西北17號街上的松弛果汁工廠": "북서 17번 스트리트 주스 루스 공장",
        "西北18號街上的jet set lifestyle攝影工作室": "북서 18번 스트리트 제트 세트 라이프스타일 사진관",
        "西北1號街上的蒙大拿維德公寓": "북서 1번 스트리트 몬타나 베르데 아파트",
        "西北26號街上的巴迪廢車": "북서 26번 스트리트 버디스 자동차 폐차장",
        "西北2號大街上的vinnie's towing車庫": "북서 2번 애비뉴 비니스 견인 차고",
        "西北2號大街上的百輪炸街改裝": "북서 2번 애비뉴 라이드아웃 커스텀",
        "西北3號大街與西北5號街交叉口的住宅": "북서 3번 애비뉴와 북서 5번 스트리트 교차로 모퉁이 주택",
        "西北3號街上的bienvenidos小超市": "북서 3번 스트리트 비엔베니도스 미니마트",
        "西北3號街上的perez美髮沙龍": "북서 3번 스트리트 살롱 페레스",
        "西北3號街上的羅恩加油站": "북서 3번 스트리트 론 주유소",
        "西北3號街上的薩菲亞餐廳": "북서 3번 스트리트 사피아 레스토랑",
        "西北4號大街上的cooper scott shipping公司": "북서 4번 애비뉴 쿠퍼 스콧 해운 회사",
        "西北4號大街上的riverbank": "북서 4번 애비뉴 리버뱅크",
        "西北4號大街上的中心商場": "북서 4번 애비뉴 센트로 쇼핑몰",
        "西北4號大街上的君康藥房": "북서 4번 애비뉴 파르마시아 투 살루드",
        "西北4號大街上的小古巴紀念品店": "북서 4번 애비뉴 리틀 쿠바 기념품점",
        "西北4號大街上的尖頂劇院": "북서 4번 애비뉴 스파이어 극장",
        "西北4號大街上的市中心地鐵站": "북서 4번 애비뉴 도심 지하철역",
        "西北4號大街上的市政金屬": "북서 4번 애비뉴 뮤니시펄 메탈스",
        "西北4號大街上的熱霧": "북서 4번 애비뉴 트로픽 헤이즈",
        "西北4號大街上的發薪日貸款": "북서 4번 애비뉴 급여 담보 대출점",
        "西北4號大街上的羅西塔古巴咖啡廳": "북서 4번 애비뉴 로시타스 쿠바 카페",
        "西北4號大街上的脾胃好": "북서 4번 애비뉴 피위스",
        "西北4號大街上的薩布羅薩湖": "북서 4번 애비뉴 라 바카 사브로사",
        "西北4號大街上的速來錢": "북서 4번 애비뉴 패스트 캐시",
        "西北4號大街上的阿萊雅咖啡廳": "북서 4번 애비뉴 알레하스 카페",
        "西北4號大街上的鞋部落": "북서 4번 애비뉴 위 해브 슈즈",
        "西北5號街上的肯辛格塔": "북서 5번 스트리트 켄싱어 타워",
        "西北5號街上的艾米利歐汽車中心": "북서 5번 스트리트 에밀리오스 자동차 센터",
        "西北5號街上的艾米利歐汽車中心食品商店": "북서 5번 스트리트 에밀리오스 자동차 센터 식료품점",
        "西北5號街上的超優秀汽配": "북서 5번 스트리트 슈피리어 자동차 부품점",
        "西北6號街上的獾子數據中心": "북서 6번 스트리트 배저 데이터 센터",
        "西北7號大街上的切拉芙麗餐廳": "북서 7번 애비뉴 셰 러블리 식당",
        "西北7號大街上的法碧奧拉中性沙龍": "북서 7번 애비뉴 파비올라스 남녀 공용 미용실",
        "西北7號大街上的詹賈克汽修廠": "북서 7번 애비뉴 잔작스 차고",
        "西北8號大街上的殘墨紋身公司": "북서 8번 애비뉴 잉컴플리트 타투",
        "西北8號大街上的珍珠區投幣洗衣房": "북서 8번 애비뉴 라 페를 코인 세탁소",
        "西北8號大街上的白沙珠寶典當店": "북서 8번 애비뉴 화이트 샌드 귀금속 전당포",
        "西北8號大街上的罪惡城醫院": "북서 8번 애비뉴 바이스 시티 병원",
        "西北8號小街上的多拉多典當行": "북서 8번 플레이스 도라도 전당포",
        "西北8號小街上的媽媽味道咖啡廳": "북서 8번 플레이스 라 마드레 카페테리아",
        "西北8號小街上的草鈎紋身": "북서 8번 플레이스 그래스훅 타투",
        "西北8號街上的augie會計事務所": "북서 8번 스트리트 오기스 회계 사무소",
        "西北8號街上的皮特披薩": "북서 8번 스트리트 피자 피트",
        "西北8號街上的髒瑞克摩托車": "북서 8번 스트리트 더티 릭스 바이크",
        "西北9號大街與東北13號街的交叉口": "북서 9번 애비뉴 및 북동 13번 스트리트 교차로",
        "西北馬里亞納郡": "마리아나 카운티 북서부",
        "西南10號街上的折扣酒行": "남서 10번 스트리트 디스카운트 주류점",
        "西南13號大街上的全福銀行": "남서 13번 애비뉴 플리카 은행",
        "西南13號街上的亮晶電子公司": "남서 13번 스트리트 크리스털 전자제품점",
        "西南1號大街上的林蔭購物中心": "남서 1번 애비뉴 셰이디 그로브 몰",
        "西南1號大街上的西斯": "남서 1번 애비뉴 히스",
        "西南3號大街上、希羅加油站旁的住宅": "제로 주유소 옆 남서 3번 애비뉴 주택",
        "西南3號大街上的granger palm苗圃": "남서 3번 애비뉴 그레인저 야자수 묘목장",
        "西南3號大街上的joyeria empenos": "남서 3번 애비뉴 호예리아 엠페뇨스",
        "西南3號大街上的施洛特建設": "남서 3번 애비뉴 슐로트 건설",
        "西南3號大街上的雷吉家庭靈魂美食": "남서 3번 애비뉴 레지스 패밀리 소울 푸드",
        "西南3號街上的潮鴿公寓": "남서 3번 스트리트 네오 팔로마 아파트",
        "西南4號街上的13號包房": "남서 4번 스트리트 팔러 13호",
        "西南4號街上的全福銀行": "남서 4번 스트리트 플리카 은행",
        "西南4號街上的埃阿斯健身房": "남서 4번 스트리트 에이잭스 체육관",
        "西南4號街上的大圍欄hotrods": "남서 4번 스트리트 스톡야드 핫로드",
        "西南4號街上的好味手卷": "남서 4번 스트리트 테이스티 테마키",
        "西南4號街上的柏樹劉易斯村": "남서 4번 스트리트 엘우드 루이스 빌리지",
        "西南4號街上的猛受谷": "남서 4번 스트리트 파워 바텀스",
        "西南4號街上的罪七公寓": "남서 4번 스트리트 바이스 세븐 콘도",
        "西南4號街上的羅恩加油站": "남서 4번 스트리트 론 주유소",
        "西南4號街上的藍寶石酒店": "남서 4번 스트리트 호텔 사파이어",
        "西南4號街上的血寨之聲錄音室": "남서 4번 스트리트 사운드 포 사운드 녹음 스튜디오",
        "西南5號大街上的donovan banks and公司": "남서 5번 애비뉴 도너번 뱅크스 앤 코",
        "西南5號大街上的全福銀行": "남서 5번 애비뉴 플리카 은행",
        "西南5號大街上的冷杉莊園資本": "남서 5번 애비뉴 퍼크로프트 캐피털",
        "西南5號大街上的大尊爵酒店公寓": "남서 5번 애비뉴 그랜드 마제스틱 아파트 호텔",
        "西南5號大街上的永恆公寓": "남서 5번 애비뉴 이터니티 아파트",
        "西南5號大街上的花園銀行": "남서 5번 애비뉴 메이즈 은행",
        "西南5號大街上的邦茲餐吧": "남서 5번 애비뉴 본즈 비스트로",
        "西南5號大街上的阿拉利亞廣場": "남서 5번 애비뉴 아랄리아 코트",
        "西南5號大街上的雷奧奈達國家銀行": "남서 5번 애비뉴 리오나이다 국립은행",
        "西南5號大街上的韋爾斯·羅莎": "남서 5번 애비뉴 웰스 로사",
        "西南5號街上的弗蘭克華夫餅": "남서 5번 스트리트 프랭크스 와플",
        "西南5號街上的特科斯塔guns and ammo": "남서 5번 스트리트 테퀘스타 총기 및 탄약점",
        "西南5號街上的罪惡城警察局": "남서 5번 스트리트 바이스 시티 경찰서",
        "西南6號大街上的sago palm建築公司": "남서 6번 애비뉴 사고 팜 건설",
        "西南6號大街上的佳品船舶深度清潔": "남서 6번 애비뉴 그란 칼리다드 엔 보트 디테일링",
        "西南6號大街上的阿圭勒公寓": "남서 6번 애비뉴 아길라르 아파트",
        "西南6號大街上的馬文海事": "남서 6번 애비뉴 마빈스 마린",
        "西南7號大街上的juliet terrence公寓": "남서 7번 애비뉴 줄리엣 테런스 아파트",
        "西南7號大街上的威利維修中心": "남서 7번 애비뉴 윌리스 정비 센터",
        "西南7號大街上的斯雷特拖車公司": "남서 7번 애비뉴 슬레이터 견인 회사",
        "西南7號大街上的罪惡城軍火": "남서 7번 애비뉴 바이스 시티 총포상",
        "西南8號大街上的grime fighters restoration服務": "남서 8번 애비뉴 그라임 파이터스 복구 서비스",
        "西南8號大街上的朱麗葉·特倫斯公寓": "남서 8번 애비뉴 줄리엣 테런스 아파트",
        "西南8號大街上的福坡汽配": "남서 8번 애비뉴 FUPO 자동차 부품점",
        "西南8號街上的先鋒時尚": "남서 8번 스트리트 오 쿠랑",
        "西南8號街上的孔雀灣墨紋": "남서 8번 스트리트 피콕 베이 잉크",
        "西南8號街上的德莫拉酒鋪tiki酒吧": "남서 8번 스트리트 보데가 데 모라 티키 바",
        "西南8號街上的烘小點": "남서 8번 스트리트 로스 보요스",
        "西南馬里亞納郡": "마리아나 카운티 남서부",
        "西溪車道上的djb造船廠": "웨스트브룩 드라이브 DJB 조선소",
        "西溪車道上的saber貨物運輸": "웨스트브룩 드라이브 세이버 화물 및 해운",
        "西溪車道上的the lumber yard倉儲": "웨스트브룩 드라이브 목재 야적장",
        "西溪車道上的弗蘭克汽車護理": "웨스트브룩 드라이브 프랭크스 오토케어",
        "西溪車道上的弗蘭克貨運": "웨스트브룩 드라이브 프랭크스 화물 운송",
        "西溪車道上的指南針海事": "웨스트브룩 드라이브 컴퍼스 마린",
        "西溪車道上的沿海水路補給": "웨스트브룩 드라이브 워터웨이 해안 용품점",
        "西溪車道上的罪惡城船舶存放與維護設施維修車庫": "웨스트브룩 드라이브 바이스 시티 선박 보관 및 정비 시설 수리 차고",
        "西溪車道上的罪惡戴爾郡供水與污水處理部門": "웨스트브룩 드라이브 바이스데일 상하수도국",
        "西溪車道上的酒類商店": "웨스트브룩 드라이브 주류 판매점",
        "西溪車道上的阿波羅石料工廠": "웨스트브룩 드라이브 아폴로 골재 공장",
        "西罪惡戴爾郡": "바이스데일 카운티 서부",
        "西羅亞爾街上的down time咖啡館": "서부 로얄 스트리트 다운 타임 카페",
        "西羅亞爾街上的plus停車場": "서부 로얄 스트리트 플러스 파킹",
        "西羅亞爾街上的全福銀行": "서부 로얄 스트리트 플리카 은행",
        "西羅亞爾街上的共享辦公": "서부 로얄 스트리트 코스페이스",
        "西羅亞爾街上的德里斯科塔": "서부 로얄 스트리트 드리스콜 타워",
        "西羅亞爾街上的惡魔雞雞": "서부 로얄 스트리트 포요 디아블로",
        "西羅亞爾街上的河畔瓦爾德瑪": "서부 로얄 스트리트 발데마르 온 더 리버",
        "西羅亞爾街上的辣媽咖啡廳": "서부 로얄 스트리트 맘마 시타스",
        "詹賈克汽修廠": "잔작스 차고",
        "諾拉": "놀라",
        "諾瓦修車行": "노바 자동차 정비소",
        "諾蘭中心停車場": "놀런 센터 주차장",
        "警方扣押車輛停車場": "경찰 압류 차량 보관소",
        "豐土農場": "랜드 오브 플렌티 농장",
        "豪氏乳業": "하우 낙농장",
        "貝塔音頻與電子產品": "베타 오디오 앤 일렉트로닉스",
        "貝爾鎮": "벨빌",
        "貝爾鎮商場": "벨빌 상가",
        "貝爾鎮水處理廠": "벨빌시 수처리 시설",
        "貝爾鎮的農家妙藥農用設備與貨運維修店": "벨빌 팜픽스 농기계 및 운반 장비 정비소",
        "貝爾鎮警察局": "벨빌 경찰서",
        "貪婪石油": "애버리스 석유",
        "費魯喬·圖齊": "페루초 투치",
        "賓友": "빔유",
        "賽車場車庫": "경주로 차고",
        "超優秀汽配": "슈피리어 자동차 부품점",
        "超寶貴！市場": "수페르프레시오스 마켓",
        "路易斯二手車": "루이스 중고차 매장",
        "路边": "길가",
        "路邊": "길가",
        "軍刀貨運配送中心": "세이버 해운 물류 센터",
        "軟木塞酒行": "코크드 와인 뱅크",
        "辣媽咖啡廳": "맘마 시타스",
        "農場": "농장",
        "農家妙藥農用設備與貨運維修店": "팜픽스 농기계 및 운반 장비 정비소",
        "農民步道上的jade苗圃": "파머스 워크 제이드 묘목장",
        "農民步道上的mala exotic fruit農場": "파머스 워크 말라 열대 과일 농장",
        "農民步道上的redlands農場": "파머스 워크 레드랜즈 농장",
        "農物來": "번치 농장",
        "通靈算命": "심령 점술소",
        "速來錢": "패스트 캐시",
        "道爾頓島會所": "돌턴 섬 클럽",
        "道路中央": "도로 중앙",
        "達爾歡購": "데일스 숍웰",
        "達陣區": "엔드존",
        "邦納溫泉酒店": "배너 호텔 앤 스파",
        "邦茲餐吧": "본즈 비스트로",
        "郁馬卷餅": "유마 타코",
        "郊區服飾": "서브어반",
        "都市傳奇": "어반 레전즈",
        "酒類商店": "주류 판매점",
        "里奇輪胎公司": "리키스 타이어 회사",
        "里米尼商場": "리미니 몰",
        "金合歡街上的噴漆室": "아카시아 스트리트 페이 앤 스프레이",
        "金合歡街上的大喬靚車": "아카시아 스트리트 빅 조스 오토 글로우",
        "金合歡街上的野豚星": "아카시아 스트리트 호그 스타즈",
        "銅臭": "에플루비아",
        "鏽錨": "더 러스티 앵커",
        "長廊餐吧": "프롬나드 비스트로",
        "長船車道上的sea brisket燒烤店": "롱십 드라이브 시 브리스킷 그릴",
        "長船車道上的the bar and餐廳": "롱십 드라이브 바 겸 식당",
        "長船車道上的沃森灣紋身": "롱십 드라이브 왓슨 베이 타투",
        "長船車道上的皇后冰淇淋": "롱십 드라이브 퀸스 크림",
        "長船車道上的魚鈎佬魚餌店": "롱십 드라이브 후커스 낚시 미끼점",
        "關鍵線粉刷匠": "키라인 페인팅",
        "阿卡迪亞大廈": "아르카디아 타워",
        "阿德米拉爾車道上的查菲爾德倉儲物流公司": "애드미럴 드라이브 챗필드 보관 및 물류",
        "阿拉利亞廣場": "아랄리아 코트",
        "阿波羅石料": "아폴로 골재",
        "阿波羅石料工廠": "아폴로 골재 공장",
        "阿澤利亞街上的y酒店": "아젤리아 스트리트 Y 호텔",
        "阿爾法加油站": "알파 주유소",
        "阿爾法大廈": "알파 타워",
        "阿爾法租賃行": "알파 렌털",
        "阿爾法運動": "알파 스포츠",
        "阿琳舊貨店": "알린스 중고품점",
        "阿米尼塔路上的快錢發薪日貸款": "아미니타 로드 퀵 벅 페이데이 론",
        "阿萊雅咖啡廳": "알레하스 카페",
        "隆班銀行": "LOM 은행",
        "雅各布酒館": "제이컵스 선술집",
        "雙子星大廈": "제미니 타워",
        "雞客提基酒吧": "치키스 티키 바",
        "雪松街上的廢棄建築群": "시더 스트리트 방치된 건물들",
        "零英里空軍基地": "마일 제로 비행장",
        "雷吉家庭靈魂美食": "레지스 패밀리 소울 푸드",
        "雷奧奈達carrier倉儲區": "리오나이다 캐리어 창고",
        "雷奧奈達highway patrol": "리오나이다 고속도로 순찰대",
        "雷奧奈達industrial服務": "리오나이다 산업 서비스",
        "雷奧奈達國家銀行": "리오나이다 국립은행",
        "雷奧奈達州立監獄": "리오나이다 주립 교도소",
        "雷奧奈達汽車城": "리오나이다 오토 월드",
        "雷奧奈達蘭托礁島小超市": "리오나이다 키 렌토 미니마트",
        "雷奧奈達高點": "리오나이다 포인트",
        "雷尼餐館": "레니스 식당",
        "電光獠牙紋身": "일렉트릭 팽 타투",
        "電子大道": "일렉트릭 불러바드",
        "電站路上的環球石油鵜鶘谷頁岩開採壓裂設施": "파워스테이션 로드 글로브 오일 펠리컨 밸리 셰일 채굴 시설",
        "霍恩貝克農場": "혼백 농장",
        "青年大道上的freightfate貨運與倉儲公司": "엘 호벤 대로 프레이트페이트 화물 및 보관 서비스",
        "青年大道上的南區ubermacht dealers": "엘 호벤 대로 사우스사이드 우베르막트 대리점",
        "青年大道上的卡瑪德文社區中心": "엘 호벤 대로 카마르 데번 커뮤니티 센터",
        "青年大道上的埃內斯托典當行": "엘 호벤 대로 에르네스토스 전당포",
        "青年大道上的希羅加油站": "엘 호벤 대로 제로 주유소",
        "青年大道上的悠游展廳": "엘 호벤 대로 갤리밴터 전시장",
        "青年大道上的日出優質汽車": "엘 호벤 대로 선라이즈 프리미엄 오토",
        "青年大道上的狗兄弟紋身工作室": "엘 호벤 대로 도그하우스 타투 스튜디오",
        "青年大道上的發薪日貸款店": "엘 호벤 대로 급여일 대출점",
        "青年大道上的罪惡城metro lic辦公室": "엘 호벤 대로 바이스 시티 지하철 LIC 사무소",
        "青年大道上的羅恩加油站": "엘 호벤 대로 론 주유소",
        "青年大道上的菲爾武裝國度": "엘 호벤 대로 필스 아뮤네이션",
        "青年大道上的饞西施": "엘 호벤 대로 체이시스",
        "青年大道上的馬林車行": "엘 호벤 대로 말린 모터스",
        "青年大道上的鰐魚廣場": "엘 호벤 대로 게이터 플라자",
        "靛藍街上的維納斯健身房": "인디고 스트리트 비너스 피트니스",
        "韋沃街上的羅布斯塔咖啡屋": "우에보 스트리트 로부스타 커피 하우스",
        "韋爾斯·羅莎": "웰스 로사",
        "飛鯨水上飛機探險旅遊": "플라잉 웨일 수상비행기 체험",
        "飢渴海狸便利店": "이거 비버 익스프레스",
        "饞西施": "체이시스",
        "馬佐利意式咖啡廳": "마르촐리 이탈리안 카페",
        "馬克西莫燒烤": "막시모 그릴",
        "馬文海事": "마빈스 마린",
        "馬林車行": "말린 모터스",
        "馬歇爾珠寶": "마셜스",
        "馬里亞納郡": "마리아나 카운티",
        "馬里亞納郡治安官辦公室": "마리아나 카운티 보안관청",
        "馬里波薩酒吧": "마리포사 바",
        "髒瑞克摩托車": "더티 릭스 바이크",
        "高速公路入口": "고속도로 입구",
        "高速公路出口": "고속도로 출구",
        "鬩神星": "에리스",
        "魚鈎佬魚餌店": "후커스 낚시 미끼점",
        "魯莫科斯應急服務站69號": "루먹스 응급 서비스 69번 센터",
        "魯莫科斯郡": "루먹스 카운티",
        "魯莫科斯郡中部": "루먹스 카운티 중부",
        "魯莫科斯郡西部": "루먹스 카운티 서부",
        "鮮萃咖啡": "프레스코",
        "鯨驚奇": "더 원더 웨일",
        "鰐魚小屋": "게이터 섀크",
        "鰐魚廣場": "게이터 플라자",
        "鰐魚王冒險高爾夫": "킹 게이터 어드벤처 골프",
        "鵜鶘谷游客中心": "펠리컨 밸리 방문자 센터",
        "鹿皮沼澤": "벅스킨 습지",
        "麗人沙龍": "살롱 벨",
        "麥基特里克農場": "맥키트릭 농장",
        "麵包師的烤架": "더 베이커스 랙",
        "黑熊咖啡廳": "블랙 베어 카페",
        "黑瑪瑙沙龍": "오닉스 미용실",
        "黑色雄鷹": "블랙 이글",
        "黑點紋身": "블랙 스폿 타투",
        "孔雀湾": "피콕 베이",
        "孔雀灣": "피콕 베이",
        "大鹅礁岛": "구스 키",
        "大鵝礁島": "구스 키",
        "鹈鹕谷": "펠리컨 밸리",
        "鵜鶘谷": "펠리컨 밸리",
        "塔拉罗科湖": "탈랄로코 호수",
        "塔拉羅科湖": "탈랄로코 호수",
        "鲁莫科斯郡北部": "루먹스 카운티 북부",
        "魯莫科斯郡北部": "루먹스 카운티 북부",
        "北马里亚纳郡": "마리아나 카운티 북부",
        "北馬里亞納郡": "마리아나 카운티 북부",
        "南伦纳德郡": "레너드 카운티 남부",
        "南倫納德郡": "레너드 카운티 남부",
        "珠光区": "데코르 지구",
        "珠光區": "데코르 지구",
        "罪恶城": "바이스 시티",
        "罪惡城": "바이스 시티",
        "翡翠泉牧场": "에메랄드 스프링스 목장",
        "滨海车道上的奶大王": "쇼어 드라이브 밀크 킹",
        "d街上的蓝庄": "D 스트리트 블루 햄릿",
        "罗西塔古巴咖啡厅": "로시타스 쿠바 카페",
        "海滨大街上的听觉专家": "쇼어프런트 애비뉴 오럴 엑스퍼트",
        "北罪恶大街上的穿心纹身": "북부 바이스 애비뉴 크로스 마이 하트 타투",
        "大洋海滩酒行": "오션 비치 주류점",
        "海螺王": "콩크 킹",
        "西罗亚尔街上的辣妈咖啡厅": "서부 로얄 스트리트 맘마 시타스",
        "罪恶城消防救援站09号": "바이스 시 소방구조대 09번 센터",
        "道尔顿岛会所": "돌턴 섬 클럽",
        "托雷利面包坊": "토레리 브레드",
        "特罗曼超市": "트롯먼스 슈퍼마켓",
        "苏美尔": "더 수메리안",
        "巴辛车道上的plus停车场": "베이슨 드라이브 플러스 파킹",
        "菲茨杰拉德": "더 피츠제럴드",
        "棕榈酒行": "팔미스 주류점",
        "西北17号大街上的希罗食品商店": "북서 17번 애비뉴 제로 푸드 마트",
        "翡翠泉乡村商店": "에메랄드 스프링스 컨트리 스토어",
        "大西洋大街上的海岸纪念品": "애틀랜틱 애비뉴 코스털 기념품점",
        "henry j edwards airport办公楼": "헨리 J 에드워즈 공항 사무실",
        "岩枫大街上的安柏西亚酒行": "시커모어 애비뉴 앰브로시아 주류점",
        "萨雷娜平价商店": "사레나스 할인점",
        "日落车道上的巧丝岛屿服饰": "선셋 드라이브 니프티 스레즈 아일랜드 웨어",
        "维奥拉街上的坟场纹身": "비올라 스트리트 본야드 타투",
        "西溪车道上的弗兰克货运": "웨스트브룩 드라이브 프랭크스 화물 운송",
        "三巡酒行": "스리 시츠 주류점",
        "青年大道上的马林车行": "엘 호벤 대로 말린 모터스",
        "加泰罗尼亚路上的上岸纪念品": "카탈란 웨이 워시드 어쇼어 기념품점",
        "南岸塔": "사우스 쇼어 타워",
        "大西洋大街上的易择电子": "애틀랜틱 애비뉴 이지 일렉트로닉스",
        "杀戮情报补给": "킬텔리전스 보급품점",
        "奥卡拉豪庭": "오칼라 코트",
        "棕榈皇后大街上的福巴纹身": "퀸 팜 애비뉴 푸바 타투",
        "农家妙药农用设备与货运维修店": "팜픽스 농기계 및 운반 장비 정비소",
        "蝉大街上的hamlet community药店": "시케이다 애비뉴 햄릿 지역 약국",
        "奥洛夫物流": "오를로프 물류",
        "27号路上的安柏西亚的火车站": "27번 도로 앰브로시아 기차역",
        "西南5号大街上的花园银行": "남서 5번 애비뉴 메이즈 은행",
        "海滨大街上的plus停车场": "쇼어프런트 애비뉴 플러스 파킹",
        "汤普森大街上的礼品够够": "톰슨 애비뉴 기프트 어 고고",
        "45号路上的乔乔鱼饵店": "45번 도로 조조스 낚시 미끼점",
        "西北16号街上的sauerbrey's plumbing服务与配件": "북서 16번 스트리트 사워브리스 배관 서비스 및 부품",
        "97号路上的嗦皮士": "97번 도로 십스터",
        "东南1号大街上的市中心纹身公司": "남동 1번 애비뉴 다운타운 타투 회사",
        "蝉大街上的泽克玩意": "시케이다 애비뉴 지크스 전자기기점",
        "甜心派咖啡厅": "더 스위티 파이 카페",
        "马克西莫烧烤": "막시모 그릴",
        "35号路上的auto shop服务与维修": "35번 도로 자동차 정비 및 수리점",
        "月石精品店": "문스톤 부티크",
        "贝塔音频与电子产品": "베타 오디오 앤 일렉트로닉스",
        "汤普森大街上的l.t.d.加油站": "톰슨 애비뉴 L.T.D. 주유소",
        "格伦伍德大街上的快感歌舞": "글렌우드 애비뉴 딜라이츠 카바레",
        "果园大街上的超值天地": "오처드 애비뉴 바겐 월드",
        "buddies汽车配件店": "버디스 자동차 부품점",
        "大西洋大街上的诺拉": "애틀랜틱 애비뉴 놀라",
        "诺兰中心停车场": "놀런 센터 주차장",
        "西溪车道上的酒类商店": "웨스트브룩 드라이브 주류 판매점",
        "大围栏hotrods": "스톡야드 핫로드",
        "速来钱": "패스트 캐시",
        "西南5号大街上的邦兹餐吧": "남서 5번 애비뉴 본즈 비스트로",
        "盖尔霍恩大街上的cash flow发薪日贷款": "겔혼 애비뉴 캐시 플로 페이데이 론",
        "维拉罗塔车道上的活力萌宠兽医所": "벨라 로타 드라이브 펫 펩 동물병원",
        "弗州木兰路上的海滨银行": "스위트베이 로드 쇼어프런트",
        "金手指": "두아 도르",
        "海岸线市场": "쇼어라인 마켓",
        "西溪车道上的djb造船厂": "웨스트브룩 드라이브 DJB 조선소",
        "翡翠泉车道上的翡翠泉乡村商店": "에메랄드 스프링스 드라이브 에메랄드 스프링스 컨트리 스토어",
        "183号路上的新秀汽车旅馆": "183번 도로 스탈릿 모텔",
        "罪恶黑墨纹身": "바이스 잉크 타투",
        "gibson兄弟合作银行": "깁슨 형제 협동 은행",
        "幻想": "이마지나치오네",
        "灯塔环道上的诺拉": "비컨 서클 놀라",
        "滨海车道上的尚活酒店": "쇼어 드라이브 더 하이 라이프 호텔",
        "西北3号街上的perez美发沙龙": "북서 3번 스트리트 살롱 페레스",
        "撒哈拉data center火车站": "사하라 데이터 센터 기차역",
        "西南4号街上的大围栏hotrods": "남서 4번 스트리트 스톡야드 핫로드",
        "西南4号街上的猛受谷": "남서 4번 스트리트 파워 바텀스",
        "临港大街上的海滩玫瑰公寓": "하버사이드 애비뉴 비치 로즈 아파트",
        "北罪恶大街上的xyz市场": "북부 바이스 애비뉴 XYZ 마켓",
        "安柏西亚农场and安柏西亚谷物供应": "앰브로시아 농장 및 곡물 공급소",
        "折返点": "스위치백 포인트",
        "绿叶林克斯乡村俱乐部与高尔夫球场": "리프 링크스 컨트리 클럽 및 골프장",
        "巨人国际生产场地": "골리앗 글로벌 생산 시설",
        "南罪恶大街上的德莫拉酒铺dj stage": "남부 바이스 애비뉴 보데가 데 모라 DJ 무대",
        "塔拉罗科湖路上的塔拉罗科lumber公司": "탈랄로코 호수 로드 탈랄로코 목재 회사",
        "天眼通灵": "서드 아이 사이킥",
        "d街上的orquidea咖啡馆": "D 스트리트 카페 오르키데아",
        "活力萌宠兽医所": "펫 펩 동물병원",
        "飞鲸水上飞机探险旅游": "플라잉 웨일 수상비행기 체험",
        "the bloom农场": "더 블룸 농장",
        "海滨大街上的罪恶海滩警察总部": "쇼어프런트 애비뉴 바이스 비치 경찰 본부",
        "命运咖啡": "페이츠 브루",
        "大平原路上的buddies汽车配件店": "그레이트 플레인 로드 버디스 자동차 부품점",
        "希罗便利店": "제로 편의점",
        "蝉大街上的萨拉中性沙龙": "시케이다 애비뉴 사라스 남녀 공용 미용실",
        "agricore mining集团": "애그리코어 광업 그룹",
        "海岸线公园地铁站": "쇼어라인 공원 지하철역",
        "拉维拉车道上的飞鲸水上飞机探险旅游": "라벨라 드라이브 플라잉 웨일 수상비행기 체험",
        "青年大道上的希罗加油站": "엘 호벤 대로 제로 주유소",
        "瑙蒂克斯公寓": "노티커스 콘도",
        "北溪车道上的军刀货运配送中心": "노스브룩 드라이브 세이버 해운 물류 센터",
        "福尔图那街上的梅扎塞加意式咖啡": "포르투나 스트리트 메차세가 에스프레소",
        "西北12号街上的吉欧迪餐厅": "북서 12번 스트리트 주디스 식당",
        "晚宁沙地的常青商场": "웨이닝 샌즈 에버그린 몰",
        "垃圾转运服务、填埋与回收设施": "웨이스트 트랜스퍼 서비스 매립 및 재활용 시설",
        "sanders废物回收": "샌더스 폐품 처리장",
        "大西洋大街上的marina酒店": "애틀랜틱 애비뉴 마리나 호텔",
        "珍珠区投币洗衣房": "라 페를 코인 세탁소",
        "大西洋大街上的得露泳衣": "애틀랜틱 애비뉴 델루지 수영복",
        "东北1号大街上的法院地铁站": "북동 1번 애비뉴 법원 지하철역",
        "繁缕街上的breeze铺路工程": "칙위드 스트리트 브리즈 포장 공사",
        "9号路上的罪恶城赌场": "9번 도로 바이스 시티 카지노",
        "狗兄弟纹身工作室": "도그하우스 타투 스튜디오",
        "汤普森大街上的达阵区": "톰슨 애비뉴 엔드존",
        "滨海车道上的奥卡拉豪庭": "쇼어 드라이브 오칼라 코트",
        "9号路上的盖尔霍恩港的火车站": "9번 도로 포트 겔혼 기차역",
        "海景酒店": "오션 뷰 호텔",
        "东北罪恶小巷上的隆班银行": "북동 바이스 코트 LOM 은행",
        "卡历博手表与珠宝": "캘리버 시계 및 보석점",
        "牛肝菌街上的警方扣押车辆停车场": "페니 번 스트리트 경찰 압류 차량 보관소",
        "24-7超市": "24-7 슈퍼마켓",
        "西北17号街上的levelheaded machining公司": "북서 17번 스트리트 레벨헤디드 기계 가공 회사",
        "东北4号大街上的红心杰克": "북동 4번 애비뉴 잭 오브 하츠",
        "bienvenidos小超市": "비엔베니도스 미니마트",
        "弗州木兰路上的the雷奥奈达brewing公司": "스위트베이 로드 리오나이다 양조 회사",
        "港口礁岛环路上的罪恶戴尔郡污水处理厂": "하버 키 루프 바이스데일 폐수 처리장",
        "岩枫大街上的罗拉酒吧": "시커모어 애비뉴 롤라스 칸티나",
        "孔雀珠宝": "피콕",
        "97号路上的vargo加油站": "97번 도로 바르고스 주유소",
        "183号路上的阿尔法加油站": "183번 도로 알파 주유소",
        "贝尔镇警察局": "벨빌 경찰서",
        "永恒珍奇": "타임리스 피큘리어스",
        "9号路上的塞缪尔木工": "9번 도로 새뮤얼스 목공소",
        "榛林苗圃": "헤이즐우드 묘목장",
        "河湾路上的safe hands commercial仓储": "리버벤드 로드 세이프 핸즈 상업용 보관소",
        "卡普里经典美式肌肉车车库": "카프리 클래식 아메리칸 머슬 정비소",
        "汤普森大街上的阿尔法运动": "톰슨 애비뉴 알파 스포츠",
        "布莱恩码头船厂": "브라이언스 보트 정비소 및 마리나",
        "西南8号大街上的grime fighters restoration服务": "남서 8번 애비뉴 그라임 파이터스 복구 서비스",
        "格雷丝大街上的贝尔镇商场": "그레이스 애비뉴 벨빌 상가",
        "格里塞特大街上的好哒仓储批发": "그리제트 애비뉴 라이토 캐시 앤 캐리",
        "盖尔霍恩大街上的traders union industrial用品": "겔혼 애비뉴 트레이더스 유니언 산업용품점",
        "拉克斯·阿波罗高地": "럭스 아폴로 하이츠",
        "阿拉利亚广场": "아랄리아 코트",
        "战车酒店": "채리엇 호텔",
        "农民步道上的redlands农场": "파머스 워크 레드랜즈 농장",
        "特科斯塔北地铁站": "테퀘스타 북부 지하철역",
        "蝉大街上的l.t.d.加油站": "시케이다 애비뉴 L.T.D. 주유소",
        "多洛斯名车租赁": "돌로스 고급차 대여점",
        "97号路上的the harrelson建筑": "97번 도로 더 해럴슨 빌딩",
        "汤普森大街上的蟹蟹妈妈！": "톰슨 애비뉴 크로 마마",
        "卡利多尼亚大道上的oldcross农场": "칼레도니아 대로 올드크로스 농장",
        "forelock马厩": "포어록 마구간",
        "阿波罗石料": "아폴로 골재",
        "虾省钱": "쉬림프 앤 세이브",
        "福坡汽配": "FUPO 자동차 부품점",
        "罪七公寓健身房": "바이스 세븐 콘도 체육관",
        "海景公寓": "비스타 알 마르 아파트",
        "东罗亚尔街上的雷奥奈达高点": "이스트 로얄 리오나이다 포인트",
        "海铃大街上的沃森载具租赁": "시벨 애비뉴 왓슨 렌털 차량 대여점",
        "9号路上的scrap and salvage车库": "9번 도로 스크랩 앤 샐비지 차고",
        "卡普里乡村俱乐部": "카프리 컨트리 클럽",
        "罪恶戴尔郡警察局": "바이스데일 경찰서",
        "切斯提蒂大街上的health, self and happiness": "채스티티 애비뉴 헬스 셀프 앤 해피니스",
        "西南7号大街上的斯雷特拖车公司": "남서 7번 애비뉴 슬레이터 견인 회사",
        "希罗食品商店": "제로 푸드 마트",
        "岩枫大街上的满饱珠": "시커모어 애비뉴 마블스",
        "西南4号街上的蓝宝石酒店": "남서 4번 스트리트 호텔 사파이어",
        "安柏西亚警察局": "앰브로시아 경찰서",
        "罪恶城军火": "바이스 시티 총포상",
        "汉克华夫饼": "행크스 와플",
        "东北5号大街上的24-7超市": "북동 5번 애비뉴 24-7 슈퍼마켓",
        "棕榈皇后大街上的希罗加油站": "퀸 팜 애비뉴 제로 주유소",
        "9号路上的费鲁乔·图齐": "9번 도로 페루초 투치",
        "大西洋大街上的浪浪商店": "애틀랜틱 애비뉴 웨이브스",
        "奥尔得尼乔氏三明治": "올더니 조스",
        "120号路上的格里芬靶场": "120번 도로 그리핀 사격장",
        "菲尔武装国度": "필스 아뮤네이션",
        "阋神星": "에리스",
        "新秀汽车旅馆": "스탈릿 모텔",
        "西北5号街上的艾米利欧汽车中心食品商店": "북서 5번 스트리트 에밀리오스 자동차 센터 식료품점",
        "97号路上的藏金窟": "97번 도로 볼트",
        "the shore夜店": "더 쇼어 클럽",
        "西北5号街上的肯辛格塔": "북서 5번 스트리트 켄싱어 타워",
        "东北4号大街上的柯克伍德配送": "북동 4번 애비뉴 커크우드 유통",
        "马佐利意式咖啡厅": "마르촐리 이탈리안 카페",
        "transport security服务": "트랜스포트 시큐리티 서비스",
        "蝉大街上的hamlet traders当铺": "시케이다 애비뉴 햄릿 트레이더스 전당포",
        "青年大道上的罗恩加油站": "엘 호벤 대로 론 주유소",
        "西溪车道上的沿海水路补给": "웨스트브룩 드라이브 워터웨이 해안 용품점",
        "永恒公寓": "이터니티 아파트",
        "海滨大街上的大洋海滩sixth and harper": "쇼어프런트 애비뉴 오션 비치 식스 앤 하퍼",
        "海滩有请": "비치 플리즈",
        "down town当铺": "다운타운 전당포",
        "克罗基特道上的帅披": "크로켓 테라스 슬링어",
        "西北17号街上的杰克逊军火—武装国度": "북서 17번 스트리트 잭슨 총포상 - 아뮤네이션",
        "中心商场": "센트로 쇼핑몰",
        "汤普森大街上的茧足": "톰슨 애비뉴 캘러스",
        "巴纳克尔小路上的沃森湾警察局": "바너클 레인 왓슨 베이 경찰서",
        "benholm住宅": "벤홀름 레지던스",
        "艾米利欧汽车中心": "에밀리오스 자동차 센터",
        "哈里森港": "해리슨 항구",
        "日落车道上的鲸惊奇": "선셋 드라이브 더 원더 웨일",
        "牧人烧": "러슬러스 그릴",
        "韦尔斯·罗莎": "웰스 로사",
        "珊瑚大街上的希罗食品商店": "코럴 애비뉴 제로 푸드 마트",
        "小古巴纪念品店": "리틀 쿠바 기념품점",
        "土泉车道上的采石场": "샐로 스프링스 드라이브 채석장",
        "南罪恶大街上的bayview公寓": "남부 바이스 애비뉴 베이뷰 아파트",
        "404号路上的罗恩加油站": "404번 도로 론 주유소",
        "东南3号街上的里科·赫胥黎酒店": "남동 3번 스트리트 리코 헉슬리 호텔",
        "鼎盛": "제니스",
        "西南8号街上的孔雀湾墨纹": "남서 8번 스트리트 피콕 베이 잉크",
        "联合糖晶糖厂": "얼라이드 크리스털 제당 공장",
        "临港大街上的隆班银行": "하버사이드 애비뉴 LOM 은행",
        "德尔菲诺环道上的奥尔得尼乔氏三明治": "델피노 서클 올더니 조스",
        "沃金斯汽配": "왓킨스 자동차 부품점",
        "悠游展厅": "갤리밴터 전시장",
        "美洲蒲葵大街上的希罗便利店": "팔메토 애비뉴 제로 편의점",
        "牡蛎岬加油站": "오이스터 포인트 주유소",
        "北罪恶大街上的理查森珠宝钻石": "북부 바이스 애비뉴 리처드슨 귀금속 및 다이아몬드",
        "安柏西亚的火车站": "앰브로시아 기차역",
        "格伦伍德大街上的june进出口公司": "글렌우드 애비뉴 준 수출입 회사",
        "罪恶城市政厅": "바이스 시티 시청",
        "市中心纹身公司": "다운타운 타투 회사",
        "加泰罗尼亚路上的达阵区": "카탈란 웨이 엔드존",
        "powells construction用品供应": "파월스 건축자재점",
        "巴洛街上的铜臭": "발로 스트리트 에플루비아",
        "折扣酒行": "디스카운트 주류점",
        "佩妮·豪斯": "페니 하우스",
        "西溪车道上的saber货物运输": "웨스트브룩 드라이브 세이버 화물 및 해운",
        "西南4号街上的好味手卷": "남서 4번 스트리트 테이스티 테마키",
        "藏金窟": "볼트",
        "日出优质汽车": "선라이즈 프리미엄 오토",
        "德莫拉酒铺dj stage": "보데가 데 모라 DJ 무대",
        "傍湾车道上的丹克沃斯父子": "베이사이드 드라이브 댕크워스 앤 선즈",
        "大西洋大街上的汉密尔顿酒店": "애틀랜틱 애비뉴 해밀턴 호텔",
        "南康宁翰车道上的伍德哈奇": "남부 커닝햄 드라이브 우드해치",
        "繁荣街上的贝尔镇警察局": "프로스페리티 스트리트 벨빌 경찰서",
        "军刀货运配送中心": "세이버 해운 물류 센터",
        "如沙岁月辅助生活养老院": "샌즈 오브 타임 생활 지원 시설",
        "35号路上的c.h.o电器": "35번 도로 C.H.O. 가전제품점",
        "箭头加油站": "애로우 주유소",
        "9号路上的丹尼尔修车行": "9번 도로 대니얼스 자동차 정비소",
        "70号路上的热力滑移卡丁车场": "70번 도로 핫 스키즈 고카트장",
        "汤普森大街上的acpc": "톰슨 애비뉴 ACPC",
        "鹈鹕谷游客中心": "펠리컨 밸리 방문자 센터",
        "比夫枪行": "비프스 총기 용품점",
        "森林磨坊路上的雷德肖汽油": "포레스트 밀 로드 레드쇼스 주유소",
        "西南6号大街上的阿圭勒公寓": "남서 6번 애비뉴 아길라르 아파트",
        "南康宁翰车道上的evelyn andrews古玩店与收藏品店": "남부 커닝햄 드라이브 에벌린 앤드루스 골동품 및 수집품점",
        "红海龟路上的希罗加油站": "로거헤드 로드 제로 주유소",
        "罗宾森烘焙": "로빈슨스 베이커리",
        "南罪恶大街上的特科斯塔北地铁站": "남부 바이스 애비뉴 테퀘스타 북부 지하철역",
        "超优秀汽配": "슈피리어 자동차 부품점",
        "曙光公寓": "오럼 콘도미니엄",
        "沃森湾警察局": "왓슨 베이 경찰서",
        "lpl海龟角发电站": "LPL 토터스 헤드 발전소",
        "北康宁翰车道上的费鲁乔·图齐": "북부 커닝햄 드라이브 페루초 투치",
        "萨菲亚餐厅": "사피아 레스토랑",
        "雷尼餐馆": "레니스 식당",
        "西北4号大街上的尖顶剧院": "북서 4번 애비뉴 스파이어 극장",
        "augie会计事务所": "오기스 회계 사무소",
        "西南1号大街上的西斯": "남서 1번 애비뉴 히스",
        "无限大厦": "인피니티 타워",
        "东北6号大街上的黑玛瑙沙龙": "북동 6번 애비뉴 오닉스 미용실",
        "艾米利欧汽车中心食品商店": "에밀리오스 자동차 센터 식료품점",
        "西北12号街上的箭头加油站": "북서 12번 스트리트 애로우 주유소",
        "克罗基特道上的挑这捡那": "크로켓 테라스 디스 댓",
        "维多利亚·李珠宝店": "빅토리아 리 귀금속점",
        "海滩玫瑰公寓": "비치 로즈 아파트",
        "大西洋大街上的拉维莱特": "애틀랜틱 애비뉴 라 빌레트",
        "灰质": "그레이 매터",
        "北溪车道上的海滨银行": "노스브룩 드라이브 쇼어프런트",
        "大洋海滩sixth and harper": "오션 비치 식스 앤 하퍼",
        "傍湾车道上的fonseca广场": "베이사이드 드라이브 폰세카 플라자",
        "大西洋大街上的a and l surf商店": "애틀랜틱 애비뉴 A 앤 L 서핑 용품점",
        "斯科普兄弟回收": "스코르펜 브라더스 재활용 센터",
        "多拉多典当行": "도라도 전당포",
        "海尔斯山乡村俱乐部": "헤일스산 컨트리 클럽",
        "滴答滴": "드립 드롭스",
        "火山咖啡公司": "볼케이노 커피 회사",
        "djb造船厂": "DJB 조선소",
        "十字路口公园小商场": "크로스로드 파크 미니몰",
        "西北12号街上的海螺王": "북서 12번 스트리트 콩크 킹",
        "9号路上的buck珠宝店与当铺": "9번 도로 벅스 보석점 및 전당포",
        "罪恶海滩警察总部": "바이스 비치 경찰 본부",
        "伍德哈奇": "우드해치",
        "月石公路上的three needles recreation区域": "문스톤 고속도로 스리 니들스 휴양지",
        "海滨大街上的吃透！": "쇼어프런트 애비뉴 치도",
        "港声车道上的南岸塔": "하버 사운드 드라이브 사우스 쇼어 타워",
        "西南5号大街上的韦尔斯·罗莎": "남서 5번 애비뉴 웰스 로사",
        "克罗基特道上的蔻嘉利": "크로켓 테라스 코브가리",
        "霍恩贝克农场": "혼백 농장",
        "威皮": "바피드",
        "贝尔镇水处理厂": "벨빌시 수처리 시설",
        "西北4号大街上的鞋部落": "북서 4번 애비뉴 위 해브 슈즈",
        "河湾路上的希克斯顿拖运": "리버벤드 로드 힉스턴 운송",
        "404号路上的杰克叔叔酒行": "404번 도로 엉클 잭스 주류점",
        "亨德森医疗中心": "헨더슨 의료 센터",
        "97号路上的ron石油": "97번 도로 론 오일",
        "奶大王": "밀크 킹",
        "蝉大街上的马克西莫烧烤": "시케이다 애비뉴 막시모 그릴",
        "切斯提蒂大街上的脾胃好": "채스티티 애비뉴 피위스",
        "断橡牧场": "브로큰 오크 목장",
        "汤普森大街上的一站酒行": "톰슨 애비뉴 원 스톱 주류점",
        "plus停车场": "플러스 파킹",
        "芬恩小餐馆与鱼饵": "핀스 식당 및 낚시 미끼점",
        "拉里潟湖": "래리스 라군",
        "international online unlimited银行": "인터내셔널 온라인 언리미티드",
        "美洲蒲葵大街上的库尔特理发店": "팔메토 애비뉴 커츠 이발소",
        "南罪恶大街上的特科斯塔地铁站": "남부 바이스 애비뉴 테퀘스타 지하철역",
        "北溪车道上的帕洛公寓": "노스브룩 드라이브 팔러 아파트",
        "达阵区": "엔드존",
        "美洲蒲葵大街上的佩顿报废场中心": "팔메토 애비뉴 페이튼스 폐품 처리장",
        "levelheaded machining公司": "레벨헤디드 기계 가공 회사",
        "安柏西亚跳蚤市场": "앰브로시아 벼룩시장",
        "靛蓝街上的维纳斯健身房": "인디고 스트리트 비너스 피트니스",
        "a and l surf商店": "A 앤 L 서핑 용품점",
        "雷奥奈达国家银行": "리오나이다 국립은행",
        "穿城区地铁站": "크로스타운 지하철역",
        "红海龟路上的sloppy molly船坞牡蛎店": "로거헤드 로드 슬로피 몰리스 부두 굴 요리점",
        "棕榈皇后大街上的shoreman shipbuilding and船坞": "퀸 팜 애비뉴 쇼어맨 조선소 및 보트 야드",
        "大西洋大街上的来一口": "애틀랜틱 애비뉴 그러비스",
        "葡萄园车道上的dolly and darrell zimmermann停车场": "빈야드 드라이브 돌리 앤 대럴 짐머만 주차장",
        "东北18号街上的slab": "북동 18번 스트리트 슬랩",
        "韦沃街上的罗布斯塔咖啡屋": "우에보 스트리트 로부스타 커피 하우스",
        "404号路上的废弃工厂": "404번 도로 폐공장",
        "傍湾车道上的希罗加油站": "베이사이드 드라이브 제로 주유소",
        "土泉车道上的24-7加油站": "샐로 스프링스 드라이브 24-7 주유소",
        "厚颜叛徒": "더 치키 뮤티니어",
        "183号路上的雷奥奈达州立监狱": "183번 도로 리오나이다 주립 교도소",
        "发现街上的24-7便利店": "디스커버리 스트리트 24-7 편의점",
        "the lost mines of wonder island纪念品商店": "더 로스트 마인스 오브 원더 아일랜드 기념품점",
        "德尔菲诺环道上的苏美尔": "델피노 서클 더 수메리안",
        "大围栏305": "스톡 305",
        "grime fighters restoration服务": "그라임 파이터스 복구 서비스",
        "维奥拉街上的吃得饱汉堡": "비올라 스트리트 버거 샷",
        "西溪车道上的弗兰克汽车护理": "웨스트브룩 드라이브 프랭크스 오토케어",
        "海岸线车道上的托雷利面包坊": "쇼어라인 드라이브 토레리 브레드",
        "加泰罗尼亚路上的奶大王": "카탈란 웨이 밀크 킹",
        "奥齐乌斯酒店": "오지우스 호텔",
        "北罪恶大街上的icegem diamonds and钟表店": "북부 바이스 애비뉴 아이스젬 다이아몬드 및 시계",
        "海铃大街上的空中游廊汽车旅馆": "시벨 애비뉴 스카이 베란다 모텔",
        "9号路上的沃金斯汽配": "9번 도로 왓킨스 자동차 부품점",
        "鲸惊奇": "더 원더 웨일",
        "长船车道上的sea brisket烧烤店": "롱십 드라이브 시 브리스킷 그릴",
        "美烘咖啡公司": "브루티풀 커피 회사",
        "lpl变电站": "LPL 변전소",
        "捷诺典当行": "제논스 전당포",
        "东北1号大街上的罪恶城艺术中心地铁站": "북동 1번 애비뉴 바이스 시티 예술 센터 지하철역",
        "德尔菲诺环道上的the shore夜店": "델피노 서클 더 쇼어 클럽",
        "青年大道上的悠游展厅": "엘 호벤 대로 갤리밴터 전시장",
        "极限大厦": "리밋 타워",
        "628号路上的断橡牧场": "628번 도로 브로큰 오크 목장",
        "hamlet community药店": "햄릿 지역 약국",
        "东北3号街上的卢克雷西娅律师事务所": "북동 3번 스트리트 루크레시아 법률 그룹",
        "西北4号大街上的riverbank": "북서 4번 애비뉴 리버뱅크",
        "西北4号大街上的速来钱": "북서 4번 애비뉴 패스트 캐시",
        "磨坊站雷达基地": "밀 스테이션 레이더 기지",
        "西北8号大街上的珍珠区投币洗衣房": "북서 8번 애비뉴 라 페를 코인 세탁소",
        "海铃大街上的希罗加油站": "시벨 애비뉴 제로 주유소",
        "mala exotic fruit农场": "말라 열대 과일 농장",
        "东北2号大街上的穿城区地铁站": "북동 2번 애비뉴 크로스타운 지하철역",
        "北康宁翰车道上的卡普里警察局": "북부 커닝햄 드라이브 카프리 경찰서",
        "27号路上的渴狼酒吧": "27번 도로 더 서스티 울프",
        "哈努多卷饼": "타코 호누도",
        "rushwood logging公司": "러시우드 벌목 회사",
        "罪恶城船舶存放与维护设施维修车库": "바이스 시티 선박 보관 및 정비 시설 수리 차고",
        "新阿瓦隆公寓": "뉴 아발론 아파트",
        "404号路上的箭头加油站": "404번 도로 애로우 주유소",
        "雷奥奈达高点": "리오나이다 포인트",
        "巧丝岛屿服饰": "니프티 스레즈 아일랜드 웨어",
        "希克斯顿拖运": "힉스턴 운송",
        "汉密尔顿酒店": "해밀턴 호텔",
        "乔乔鱼饵店": "조조스 낚시 미끼점",
        "西北18号街上的jet set lifestyle摄影工作室": "북서 18번 스트리트 제트 세트 라이프스타일 사진관",
        "汤普森大街上的casa de empeno": "톰슨 애비뉴 카사 데 엠페뇨",
        "hardin road shopping区": "하딘 로드 상업 지구",
        "404号路上的盖尔霍恩港警察局": "404번 도로 포트 겔혼 경찰서",
        "梅文": "메이븐",
        "花园银行": "메이즈 은행",
        "潟湖": "라군",
        "404号路上的亚洲融合菜": "404번 도로 아시안 퓨전",
        "栗子车道上的米尔波特火车站": "체스트넛 드라이브 밀포트 기차역",
        "东北1号街上的市中心北地铁站": "북동 1번 스트리트 도심 북부 지하철역",
        "快钱发薪日贷款": "퀵 벅 페이데이 론",
        "克罗基特道上的梅扎塞加意式咖啡": "크로켓 테라스 메차세가 에스프레소",
        "临港大街上的第一脚尖": "하버사이드 애비뉴 퍼스트 포인트",
        "sea brisket烧烤店": "시 브리스킷 그릴",
        "404号路上的24-7": "404번 도로 24-7",
        "25号路上的美国国家邮政服务": "25번 도로 미국 우편 서비스",
        "东北1号街上的鞋部落": "북동 1번 스트리트 위 해브 슈즈",
        "巴洛街上的威望军火": "발로 스트리트 프레스티지 총기점",
        "水库街上的甜心派咖啡厅": "레저보어 스트리트 더 스위티 파이 카페",
        "青年大道上的巫毒提基": "엘 호벤 대로 부두 티키",
        "火烈鸟公园路上的如沙岁月辅助生活养老院": "플라밍고 파크웨이 샌즈 오브 타임 생활 지원 시설",
        "好味手卷": "테이스티 테마키",
        "vargo加油站": "바르고스 주유소",
        "快钱": "퀵 벅",
        "大西洋大街上的希罗加油站": "애틀랜틱 애비뉴 제로 주유소",
        "wave外科医生诊所": "웨이브 서전",
        "罪恶城机场中央区地铁站": "바이스 시티 공항 중앙 지하철역",
        "lpl power站": "LPL 발전소",
        "赛车场车库": "경주로 차고",
        "朱庇特路上的索普探险地": "주피터 로드 소프 어드벤처스",
        "东北18号街上的诺拉": "북동 18번 스트리트 놀라",
        "左舷小路上的大洋海滩的the haymarket": "포트사이드 레인 오션 비치 헤이마켓",
        "美杜莎音乐舞台": "라 메두사 음악 무대",
        "弗州木兰路上的永恒珍奇": "스위트베이 로드 타임리스 피큘리어스",
        "西北7号大街上的詹贾克汽修厂": "북서 7번 애비뉴 잔작스 차고",
        "白沙珠宝典当店": "화이트 샌드 귀금속 전당포",
        "翡翠泉": "에메랄드 스프링스",
        "礁石街上的一站酒行": "리프 스트리트 원 스톱 주류점",
        "弗州木兰路上的广场岛汽车旅馆": "스위트베이 로드 플라자 아일랜드 모텔",
        "邦纳温泉酒店": "배너 호텔 앤 스파",
        "南罪恶大街上的宾友": "남부 바이스 애비뉴 빔유",
        "德尔加多家庭实业": "델가도 앤 선즈",
        "9号路上的盖尔霍恩游艺集市": "9번 도로 겔혼 유원지",
        "西北3号街上的罗恩加油站": "북서 3번 스트리트 론 주유소",
        "罪恶城医院": "바이스 시티 병원",
        "市中心北地铁站": "도심 북부 지하철역",
        "怀曼汽车废品站": "와이먼스 자동차 폐차장",
        "极速探查": "퀵스코프",
        "灯塔环道上的克莱尔造型": "비컨 서클 헤어 바이 클레어",
        "临港大街上的小巷": "하버사이드 애비뉴 골목",
        "凡人之圈纹身店": "모털 코일스 타투",
        "坚毅路上的贝尔镇水处理厂": "퍼시스턴스 로드 벨빌시 수처리 시설",
        "格里塞特大街上的环球石油加油站": "그리제트 애비뉴 글로브 오일 주유소",
        "派克金融中心": "파이커 금융 센터",
        "西南5号街上的特科斯塔guns and ammo": "남서 5번 스트리트 테퀘스타 총기 및 탄약점",
        "吃得饱汉堡": "버거 샷",
        "西南5号街上的罪恶城警察局": "남서 5번 스트리트 바이스 시티 경찰서",
        "面包师的烤架": "더 베이커스 랙",
        "加勒比美食": "캐리비안 퀴진",
        "perez美发沙龙": "살롱 페레스",
        "73号路上的雷尼餐馆": "73번 도로 레니스 식당",
        "大西洋大街上的超宝贵！市场": "애틀랜틱 애비뉴 수페르프레시오스 마켓",
        "70号路上的罪恶城international机场": "70번 도로 바이스 시티 국제공항",
        "通灵算命": "심령 점술소",
        "大西洋大街上的费鲁乔·图齐": "애틀랜틱 애비뉴 페루초 투치",
        "环球石油fuel仓库": "글로브 오일 연료 저장소",
        "先锋时尚": "오 쿠랑",
        "97号路上的备得倍汽车维修店": "97번 도로 고잉 스페어 자동차 정비소",
        "东北5号大街上的大围栏305": "북동 5번 애비뉴 스톡 305",
        "大西洋大街上的马歇尔珠宝": "애틀랜틱 애비뉴 마셜스",
        "博尼塔小巷上的阿德勒之家": "보니타 코트 아들러 하우스",
        "北罪恶大街上的多洛斯名车租赁": "북부 바이스 애비뉴 돌로스 고급차 대여점",
        "电光獠牙纹身": "일렉트릭 팽 타투",
        "西北15号大街上的ride and glide": "북서 15번 애비뉴 라이드 앤 글라이드",
        "97号路上的爆盖": "97번 도로 파핀 캡스",
        "郊区服饰": "서브어반",
        "海豚车道上的岛屿之梦船舶租赁": "돌핀 드라이브 아일랜드 드림스 보트 대여점",
        "25号路上的voyages航运": "25번 도로 보야지스 해운",
        "滨海车道上的大洋海滩的哈瑟韦公寓": "쇼어 드라이브 오션 비치 해서웨이 아파트",
        "西南4号街上的埃阿斯健身房": "남서 4번 스트리트 에이잭스 체육관",
        "坞景环道上的罪恶城市政厅": "마리나 비스타 서클 바이스 시티 시청",
        "弗州木兰路上的吉姆小超市": "스위트베이 로드 짐스 미니마트",
        "9号路上的箭头加油站": "9번 도로 애로우 주유소",
        "亚洲融合菜": "아시안 퓨전",
        "湾景大街上的凡人之圈纹身店": "베이뷰 애비뉴 모털 코일스 타투",
        "雅各布酒馆": "제이컵스 선술집",
        "西北4号大街上的萨布罗萨湖": "북서 4번 애비뉴 라 바카 사브로사",
        "elm row treatment中心": "엘름 로 치료 센터",
        "杰克逊军火—武装国度": "잭슨 총포상 - 아뮤네이션",
        "东北18号街上的箭头加油站": "북동 18번 스트리트 애로우 주유소",
        "康达提斯": "콘다티스",
        "环球石油鹈鹕谷页岩开采压裂设施": "글로브 오일 펠리컨 밸리 셰일 채굴 시설",
        "黑玛瑙沙龙": "오닉스 미용실",
        "scrap and salvage车库": "스크랩 앤 샐비지 차고",
        "肌肉沙滩": "머슬 샌즈",
        "阿尔法加油站": "알파 주유소",
        "罪恶戴尔郡污水处理厂": "바이스데일 폐수 처리장",
        "鱼钩佬鱼饵店": "후커스 낚시 미끼점",
        "棕榈皇后大街上的鸡客提基酒吧": "퀸 팜 애비뉴 치키스 티키 바",
        "j.c. anglin united states法院": "J.C. 앵글린 미국 연방법원",
        "子午线公寓": "메리디언 아파트",
        "切斯提蒂大街上的卷饼大王": "채스티티 애비뉴 타코 밤",
        "惠斯勒车业": "휘슬러 모터스포츠",
        "环球石油": "글로브 오일",
        "120号路上的罪恶戴尔郡水污染控制厂": "120번 도로 바이스데일 수질오염 처리 시설",
        "卡普里火车站": "카프리 기차역",
        "西南6号大街上的马文海事": "남서 6번 애비뉴 마빈스 마린",
        "404号路上的十字路口公园小商场": "404번 도로 크로스로드 파크 미니몰",
        "evelyn andrews古玩店与收藏品店": "에벌린 앤드루스 골동품 및 수집품점",
        "维萨尔海事": "버설 마린",
        "群岛公寓": "아키펠라고 아파트",
        "葡萄园车道上的卡历博手表与珠宝": "빈야드 드라이브 캘리버 시계 및 보석점",
        "404号路上的游戏部落": "404번 도로 게임 호드",
        "盖尔霍恩赛车公园": "겔혼 모터스포츠 공원",
        "罪恶戴尔郡水污染控制厂": "바이스데일 수질오염 처리 시설",
        "罪恶城international机场": "바이스 시티 국제공항",
        "jdm国际": "J.D.M 인터내셔널",
        "丽人沙龙": "살롱 벨",
        "rodger牧场与射击场": "로저스 목장 및 사격장",
        "萨拉中性沙龙": "사라스 남녀 공용 미용실",
        "易择电子": "이지 일렉트로닉스",
        "bayview公寓": "베이뷰 아파트",
        "120号路上的阿尔法加油站": "120번 도로 알파 주유소",
        "大西洋大街上的家之豪华公寓": "애틀랜틱 애비뉴 지아 고급 콘도",
        "35号路上的安柏西亚警察局": "35번 도로 앰브로시아 경찰서",
        "铜臭": "에플루비아",
        "北溪车道上的bump and grind咖啡店": "노스브룩 드라이브 범프 앤 그라인드 커피",
        "港声车道上的海湾码头公寓": "하버 사운드 드라이브 독 오브 더 베이 콘도",
        "97号路上的雷奥奈达highway patrol": "97번 도로 리오나이다 고속도로 순찰대",
        "404号路上的奥尔得尼乔氏三明治": "404번 도로 올더니 조스",
        "皮特披萨": "피자 피트",
        "青年大道上的鳄鱼广场": "엘 호벤 대로 게이터 플라자",
        "404号路上的powells construction用品供应": "404번 도로 파월스 건축자재점",
        "简声": "심플리 사운드",
        "阿卡迪亚大厦": "아르카디아 타워",
        "汤普森大街上的哈努多卷饼": "톰슨 애비뉴 타코 호누도",
        "汤普森大街上的郁马卷饼": "톰슨 애비뉴 유마 타코",
        "冷杉庄园资本": "퍼크로프트 캐피털",
        "格雷丝大街上的明钻精切": "그레이스 애비뉴 브릴리언트 컷츠",
        "獾子数据中心": "배저 데이터 센터",
        "威望军火": "프레스티지 총기점",
        "西斯": "히스",
        "25号路上的希罗加油站": "25번 도로 제로 주유소",
        "太阳带公路上的24-7加油站": "선벨트 고속도로 24-7 주유소",
        "砰砰便利店": "파퍼스 편의점",
        "红杉剧院": "세쿼이아 극장",
        "撒哈拉": "사하라",
        "35号路上的戴夫快休": "35번 도로 데이브스 피트 스톱",
        "东北4号大街上的卡波电器": "북동 4번 애비뉴 카포 가전제품점",
        "青年大道上的埃内斯托典当行": "엘 호벤 대로 에르네스토스 전당포",
        "东巴克利车道上的维多利亚·李珠宝店": "동부 버클리 드라이브 빅토리아 리 귀금속점",
        "巴纳克尔小路上的撩人旧货": "바너클 레인 앤티퀴티즈",
        "科技高点": "테크 포인트",
        "25号路上的环球石油fuel仓库": "25번 도로 글로브 오일 연료 저장소",
        "巴纳克尔小路上的罗莉·斯考特美容美发": "바너클 레인 로리 스콧 헤어 앤 뷰티",
        "北边大街上的爱知公寓露天健身房": "노스사이드 애비뉴 아이치 콘도 야외 체육관",
        "卢奇亚诺": "루치아노스",
        "诺瓦修车行": "노바 자동차 정비소",
        "modern industry设计": "모던 인더스트리 디자인",
        "西南13号大街上的全福银行": "남서 13번 애비뉴 플리카 은행",
        "帕特森果园": "패터슨 과수원",
        "天堂环道上的阋神星": "파라디소 서클 에리스",
        "45号路上的hillcroft pasture格里森preparation设施": "45번 도로 힐크로프트 패스처 그레이슨 준비 시설",
        "35号路上的联合糖晶工厂": "35번 도로 얼라이드 크리스털 공장",
        "404号路上的典当与枪械": "404번 도로 폰 앤 건",
        "西罗亚尔街上的全福银行": "서부 로얄 스트리트 플리카 은행",
        "汤普森大街上的长廊餐吧": "톰슨 애비뉴 프롬나드 비스트로",
        "切拉芙丽餐厅": "셰 러블리 식당",
        "滨海车道上的肌肉沙滩": "쇼어 드라이브 머슬 샌즈",
        "长船车道上的the bar and餐厅": "롱십 드라이브 바 겸 식당",
        "无疆国家银行": "신프론테라 국립은행",
        "港声车道上的行政区": "하버 사운드 드라이브 더 버러",
        "汤普森大街上的安娜贝尔酒店与套房": "톰슨 애비뉴 애너벨 호텔 앤 스위트",
        "佩嘉西residences南楼": "페가시 레지던스 남쪽 타워",
        "70号路上的希罗加油站": "70번 도로 제로 주유소",
        "满潮酒店": "하이 타이드 호텔",
        "帕尔默渔业": "파머 수산",
        "丰土农场": "랜드 오브 플렌티 농장",
        "翡翠酒店": "더 에메랄드",
        "阿德米拉尔车道上的查菲尔德仓储物流公司": "애드미럴 드라이브 챗필드 보관 및 물류",
        "特科斯塔guns and ammo": "테퀘스타 총기 및 탄약점",
        "好好造型": "어 베터 유",
        "海岸线车道上的孔雀珠宝": "쇼어라인 드라이브 피콕",
        "格里森汽车旅馆": "그레이슨 모텔",
        "礼品够够": "기프트 어 고고",
        "考尔德之家": "칼더 하우스",
        "薪线贷款（24-7）": "페이라인 론스 24-7",
        "东北14号街上的当品藏货": "북동 14번 스트리트 폰 스태시",
        "北边大街上的埃斯塔克之家": "노스사이드 애비뉴 메종 에스타크",
        "丹尼尔修车行": "대니얼스 자동차 정비소",
        "walker畜牧农场": "워커 축산 농장",
        "鳄鱼小屋": "게이터 섀크",
        "美洲蒲葵大街上的薪线贷款（24-7）": "팔메토 애비뉴 페이라인 론스 24-7",
        "理查森珠宝钻石": "리처드슨 귀금속 및 다이아몬드",
        "塞缪尔木工": "새뮤얼스 목공소",
        "灯塔环道上的gibson兄弟合作银行": "비컨 서클 깁슨 형제 협동 은행",
        "水龟路上的lou's bait and bits": "테라핀 로드 루스 낚시 미끼 및 용품점",
        "珊瑚大街上的希罗加油站": "코럴 애비뉴 제로 주유소",
        "adella whittaker公寓": "아델라 휘태커 콘도",
        "大西洋大街上的vyb": "애틀랜틱 애비뉴 VYB",
        "杰克逊小路上的雅各布酒馆": "잭슨 레인 제이컵스 선술집",
        "火力倾销": "빅 샷츠",
        "美洲蒲葵大街上的淌墨": "팔메토 애비뉴 레이인 잉크",
        "卡利多尼亚大道上的战术枪支专营店": "칼레도니아 대로 택티컬 아울렛 총기점",
        "土泉车道上的满饱珠": "샐로 스프링스 드라이브 마블스",
        "巨人国际cement工厂": "골리앗 글로벌 시멘트 공장",
        "蝉大街上的榛林苗圃": "시케이다 애비뉴 헤이즐우드 묘목장",
        "南运河街上的lpl海龟角发电站": "남부 커낼 스트리트 LPL 토터스 헤드 발전소",
        "西北17号街上的vc customs": "북서 17번 스트리트 VC 커스텀",
        "加莱里纳街上的诺瓦修车行": "갈레리나 스트리트 노바 자동차 정비소",
        "傍湾车道上的破竹体育": "베이사이드 드라이브 포디엄 스포츠",
        "工业码头": "산업용 부두",
        "东北4号大街上的奥齐乌斯酒店": "북동 4번 애비뉴 오지우스 호텔",
        "西北7号大街上的切拉芙丽餐厅": "북서 7번 애비뉴 셰 러블리 식당",
        "西北4号大街上的市政金属": "북서 4번 애비뉴 뮤니시펄 메탈스",
        "shoreman shipbuilding and船坞": "쇼어맨 조선소 및 보트 야드",
        "烘小点": "로스 보요스",
        "大草泽牧场": "그래스리버스 목장",
        "美洲蒲葵大街上的hamlet city警察局": "팔메토 애비뉴 햄릿시 경찰서",
        "联合路上的雷奥奈达industrial服务": "유니언 로드 리오나이다 산업 서비스",
        "西北4号大街上的罗西塔古巴咖啡厅": "북서 4번 애비뉴 로시타스 쿠바 카페",
        "豪氏乳业": "하우 낙농장",
        "70号路上的安柏西亚农场": "70번 도로 앰브로시아 농장",
        "德尔菲诺环道上的群岛公寓": "델피노 서클 아키펠라고 아파트",
        "撒哈拉network data中心": "사하라 네트워크 데이터 센터",
        "嗦皮士": "십스터",
        "鸡客提基酒吧": "치키스 티키 바",
        "sago palm建筑公司": "사고 팜 건설",
        "微醺棕榈沙滩酒吧": "팁시 팜스 비치 바",
        "比利家兰托礁岛礼品店": "빌리스 키 렌토 기념품점",
        "27号路上的安柏西亚跳蚤市场": "27번 도로 앰브로시아 벼룩시장",
        "97号路上的潜水用品": "97번 도로 다이빙 용품점",
        "珀金斯熟食店": "퍼킨스 델리",
        "鲜萃咖啡": "프레스코",
        "97号路上的胖鸽餐厅": "97번 도로 라스 팔로마스 식당",
        "丹克沃斯父子": "댕크워스 앤 선즈",
        "97号路上的海景公寓": "97번 도로 비스타 알 마르 아파트",
        "南罪恶大街上的阿尔法运动": "남부 바이스 애비뉴 알파 스포츠",
        "大西洋大街上的加百利·威克斯勒": "애틀랜틱 애비뉴 가브리엘 웩슬러",
        "东北6号街上的瑙蒂克斯公寓": "북동 6번 스트리트 노티커스 콘도",
        "南康宁翰车道上的卡普里经典美式肌肉车车库": "남부 커닝햄 드라이브 카프리 클래식 아메리칸 머슬 정비소",
        "罪恶戴尔郡police port authority": "바이스데일 경찰 항만청",
        "傍湾车道上的辣妈咖啡厅": "베이사이드 드라이브 맘마 시타스",
        "撒哈拉体育场": "사하라 아레나",
        "好价电气用品": "베스트 프라이스드 전기용품점",
        "南罪恶大街上的杰克叔叔酒行": "남부 바이스 애비뉴 엉클 잭스 주류점",
        "切斯提蒂大街上的至强电子": "채스티티 애비뉴 임파워드 전자제품점",
        "发现街上的希罗加油站": "디스커버리 스트리트 제로 주유소",
        "东巴克利车道上的美烘咖啡公司": "동부 버클리 드라이브 브루티풀 커피 회사",
        "荒原越野": "웨이스트랜드 오프로드",
        "9号路上的罪恶戴尔郡警察局": "9번 도로 바이스데일 경찰서",
        "联合糖晶工厂": "얼라이드 크리스털 공장",
        "安柏西亚畜牧农场": "앰브로시아 가축 농장",
        "西南5号大街上的永恒公寓": "남서 5번 애비뉴 이터니티 아파트",
        "超值天地": "바겐 월드",
        "马歇尔珠宝": "마셜스",
        "月石公路上的汉克华夫饼": "문스톤 고속도로 행크스 와플",
        "索普探险地": "소프 어드벤처스",
        "青年大道上的脾胃好": "엘 호벤 대로 피위스",
        "美景车道上的24-7": "페어뷰 드라이브 24-7",
        "404号路上的ormond岛国家海岸警卫队": "404번 도로 오먼드 섬 해안경비대",
        "佩嘉西residences北楼": "페가시 레지던스 북쪽 타워",
        "东罗亚尔街上的火山咖啡公司": "이스트 로얄 볼케이노 커피 회사",
        "鞋部落": "위 해브 슈즈",
        "阿尔法租赁行": "알파 렌털",
        "南康宁翰车道上的战车酒店": "남부 커닝햄 드라이브 채리엇 호텔",
        "西北16号大街上的罪恶城机场中央区地铁站": "북서 16번 애비뉴 바이스 시티 공항 중앙 지하철역",
        "海牛体育场地铁站": "매너티스 경기장 지하철역",
        "日落车道上的月石精品店": "선셋 드라이브 문스톤 부티크",
        "群铁建筑用品": "아이언스 건축자재점",
        "埃斯卡莱拉街上的harper公寓": "에스칼레라 스트리트 하퍼 아파트",
        "至强电子": "임파워드 전자제품점",
        "吉姆小超市": "짐스 미니마트",
        "锈锚": "더 러스티 앵커",
        "东北14号街上的快钱": "북동 14번 스트리트 퀵 벅",
        "香根草小超市": "베티버 미니마켓",
        "西溪车道上的阿波罗石料工厂": "웨스트브룩 드라이브 아폴로 골재 공장",
        "金合欢街上的野豚星": "아카시아 스트리트 호그 스타즈",
        "南康宁翰车道上的微微素食熟食与烘焙店": "남부 커닝햄 드라이브 비비스 비건 델리 및 베이커리",
        "安娜贝尔酒店与套房": "애너벨 호텔 앤 스위트",
        "404号路上的珍珠屋发廊": "404번 도로 펄 하우스 미용실",
        "45号路上的天眼通灵": "45번 도로 서드 아이 사이킥",
        "小巷": "골목",
        "傍湾车道上的罪七公寓健身房": "베이사이드 드라이브 바이스 세븐 콘도 체육관",
        "手机国度": "셀폰 존",
        "marina酒店": "마리나 호텔",
        "lpl变电站建筑": "LPL 변전소 건물",
        "海岸线车道上的奥尔得尼乔氏三明治": "쇼어라인 드라이브 올더니 조스",
        "蝉大街上的威皮": "시케이다 애비뉴 바피드",
        "马里波萨酒吧": "마리포사 바",
        "l.t.d.食品商店": "L.T.D. 푸드 마트",
        "金合欢街上的喷漆室": "아카시아 스트리트 페이 앤 스프레이",
        "卡贝加街上的adella whittaker公寓": "카베가 스트리트 아델라 휘태커 콘도",
        "beacon lane市场": "비컨 레인 마켓",
        "佐拉阿姨灵魂美食": "앤트 졸라스 소울 푸드",
        "北罪恶大街上的环球石油加油站": "북부 바이스 애비뉴 글로브 오일 주유소",
        "野豚星": "호그 스타즈",
        "西北11号街上的ziggy's auto钣金维修店": "북서 11번 스트리트 지기스 자동차 차체 정비소",
        "the雷奥奈达brewing公司": "리오나이다 양조 회사",
        "弗州木兰路上的paul fisher and sons海鲜店": "스위트베이 로드 폴 피셔 앤 선즈 해산물점",
        "兰托礁岛糖果坊": "키 렌토 캔디",
        "废弃工厂": "폐공장",
        "西南3号大街上的雷吉家庭灵魂美食": "남서 3번 애비뉴 레지스 패밀리 소울 푸드",
        "东北6号大街上的旋风": "북동 6번 애비뉴 코일",
        "西南4号街上的全福银行": "남서 4번 스트리트 플리카 은행",
        "埃阿斯健身房": "에이잭스 체육관",
        "404号路上的达尔欢购": "404번 도로 데일스 숍웰",
        "汤普森大街上的全福银行": "톰슨 애비뉴 플리카",
        "sawyer's diving and废物回收": "소이어스 잠수 및 인양",
        "9号路上的佐拉阿姨灵魂美食": "9번 도로 앤트 졸라스 소울 푸드",
        "35号路上的典当城": "35번 도로 폰 시티",
        "卡尔德隆大街上的阿波罗石料": "칼데로네 애비뉴 아폴로 골재",
        "卡利多尼亚大道上的希罗加油站": "칼레도니아 대로 제로 주유소",
        "bump and grind咖啡店": "범프 앤 그라인드 커피",
        "120号路上的箭头加油站": "120번 도로 애로우 주유소",
        "理查森狩猎用品": "리처드슨 사냥용품점",
        "广场岛汽车旅馆": "플라자 아일랜드 모텔",
        "哈姆雷特废品": "햄릿 폐품 처리장",
        "指南针海事": "컴퍼스 마린",
        "9号路上的茧足": "9번 도로 캘러스",
        "隆班银行": "LOM 은행",
        "黎各便利店": "리코스 편의점",
        "巨视界": "메가문도",
        "9号路上的珠光广场": "데코 플라자 온 9",
        "蝉大街上的mariana餐厅": "시케이다 애비뉴 마리아나스 카페테리아",
        "哈姆雷特典当行": "햄릿 전당포",
        "35号路上的希罗加油站": "35번 도로 제로 주유소",
        "加百利·威克斯勒": "가브리엘 웩슬러",
        "海铃大街上的樱桃风暴": "시벨 애비뉴 더 체리 파퍼",
        "西北5号街上的超优秀汽配": "북서 5번 스트리트 슈피리어 자동차 부품점",
        "格雷仓库": "그레이 보관소",
        "科瓦乔比酒店": "코와초비 호텔",
        "环礁": "더 아톨",
        "墨水人鱼": "더 잉크드 머메이드",
        "东北14号街上的隆班银行": "북동 14번 스트리트 LOM 은행",
        "红心杰克": "잭 오브 하츠",
        "hamlet city警察局": "햄릿시 경찰서",
        "北溪车道上的商业街": "노스브룩 드라이브 상가",
        "空中游廊汽车旅馆": "스카이 베란다 모텔",
        "夹竹桃大道上的绿叶林克斯乡村俱乐部": "올리앤더 대로 리프 링크스 컨트리 클럽",
        "saber货物运输": "세이버 화물 및 해운",
        "海湾街上的罪恶城港办公楼": "걸프 스트리트 바이스 시티 항구 사무동",
        "美国国家邮政服务": "미국 우편 서비스",
        "西南7号大街上的juliet terrence公寓": "남서 7번 애비뉴 줄리엣 테런스 아파트",
        "24-7加油站": "24-7 주유소",
        "大西洋大街上的金伯利酒店": "애틀랜틱 애비뉴 더 킴벌리 호텔",
        "海岸纪念品": "코스털 기념품점",
        "旧廊雪茄": "올드 스토기스",
        "塔拉罗科lumber公司": "탈랄로코 목재 회사",
        "西南5号大街上的大尊爵酒店公寓": "남서 5번 애비뉴 그랜드 마제스틱 아파트 호텔",
        "青年大道上的发薪日贷款店": "엘 호벤 대로 급여일 대출점",
        "404号路上的ron oil便利店": "404번 도로 론 오일 편의점",
        "青年大道上的日出优质汽车": "엘 호벤 대로 선라이즈 프리미엄 오토",
        "海员公路上的辣妈咖啡厅": "매리너스 고속도로 맘마 시타스",
        "westview汽车公司": "웨스트뷰 모터스",
        "西罗亚尔街上的恶魔鸡鸡": "서부 로얄 스트리트 포요 디아블로",
        "傍湾车道上的佩嘉西residences北楼": "베이사이드 드라이브 페가시 레지던스 북쪽 타워",
        "盖尔霍恩户外": "겔혼 아웃피터스",
        "蝉大街上的拉蒙杂货店": "시케이다 애비뉴 라몬스 식료품점",
        "saint vitus医疗中心": "세인트 비투스 의료 센터",
        "大西洋大街上的命运咖啡": "애틀랜틱 애비뉴 페이츠 브루",
        "大西洋大街上的24-7": "애틀랜틱 애비뉴 24-7",
        "园生水培农业": "호티그로 수경재배",
        "西北8号街上的脏瑞克摩托车": "북서 8번 스트리트 더티 릭스 바이크",
        "雷德肖汽油": "레드쇼스 주유소",
        "海滨大街上的鞋部落": "쇼어프런트 애비뉴 위 해브 슈즈",
        "明钻精切": "브릴리언트 컷츠",
        "罗莉·斯考特美容美发": "로리 스콧 헤어 앤 뷰티",
        "北溪车道上的超有墨": "노스브룩 드라이브 하이퍼 잉크",
        "孔雀湾墨纹": "피콕 베이 잉크",
        "大尊爵酒店公寓": "그랜드 마제스틱 아파트 호텔",
        "浪浪商店": "웨이브스",
        "9号路上的饥渴海狸便利店": "9번 도로 이거 비버 익스프레스",
        "大乔靓车": "빅 조스 오토 글로우",
        "日落车道上的兰托礁岛糖果坊": "선셋 드라이브 키 렌토 캔디",
        "都市传奇": "어반 레전즈",
        "战术枪支专营店": "택티컬 아울렛 총기점",
        "卡普里警察局": "카프리 경찰서",
        "孔雀湾地铁站": "피콕 베이 지하철역",
        "滨海车道上的牡蛎岬加油站": "쇼어 드라이브 오이스터 포인트 주유소",
        "西北15号大街上的天堂出租车": "북서 15번 애비뉴 파라다이스 택시",
        "西溪车道上的the lumber yard仓储": "웨스트브룩 드라이브 목재 야적장",
        "青年大道上的馋西施": "엘 호벤 대로 체이시스",
        "茧足": "캘러스",
        "哈姆雷特工业仓储": "햄릿 산업용 창고",
        "安柏西亚酒行": "앰브로시아 주류점",
        "vinnie's towing车库": "비니스 견인 차고",
        "大佬保龄球": "킹핀 볼링장",
        "格里塞特大街上的哈姆雷特旧衣店": "그리제트 애비뉴 햄릿 중고품점",
        "佳品船舶深度清洁": "그란 칼리다드 엔 보트 디테일링",
        "爱知公寓露天健身房": "아이치 콘도 야외 체육관",
        "西南5号大街上的雷奥奈达国家银行": "남서 5번 애비뉴 리오나이다 국립은행",
        "天堂出租车": "파라다이스 택시",
        "肯辛格塔": "켄싱어 타워",
        "埃斯卡莱拉街上的黑点纹身": "에스칼레라 스트리트 블랙 스폿 타투",
        "keep safe工业仓储": "킵 세이프 산업용 창고",
        "黑色雄鹰": "블랙 이글",
        "特科斯塔地铁站": "테퀘스타 지하철역",
        "麦基特里克农场": "맥키트릭 농장",
        "serrano建材供应": "세라노 건축자재점",
        "希罗加油站": "제로 주유소",
        "青年大道上的南区ubermacht dealers": "엘 호벤 대로 사우스사이드 우베르막트 대리점",
        "希洛公寓": "샤일로 아파트",
        "雷奥奈达兰托礁岛小超市": "리오나이다 키 렌토 미니마트",
        "撩人旧货": "앤티퀴티즈",
        "岩枫大街上的比夫枪行": "시커모어 애비뉴 비프스 총기 용품점",
        "帕洛公寓": "팔러 아파트",
        "汤普森大街上的海滨银行": "톰슨 애비뉴 쇼어프런트",
        "南罪恶大街上的邦纳温泉酒店": "남부 바이스 애비뉴 배너 호텔 앤 스파",
        "美洲蒲葵大街上的箭头加油站": "팔메토 애비뉴 애로우 주유소",
        "阿尔法大厦": "알파 타워",
        "沃森载具租赁": "왓슨 렌털 차량 대여점",
        "35号路上的florence and公司": "35번 도로 플로렌스 앤 코",
        "卡里普索螃蟹屋": "칼립소스 크랩 하우스",
        "海滨大街上的梅扎塞加意式咖啡": "쇼어프런트 애비뉴 메차세가 에스프레소",
        "南区ubermacht dealers": "사우스사이드 우베르막트 대리점",
        "北康宁翰车道上的茧足": "북부 커닝햄 드라이브 캘러스",
        "石山锯木厂": "스톤 힐스 제재소",
        "嗨土泥地俱乐部": "스릴빌리 머드 클럽",
        "大草泽游客中心": "그래스리버스 방문자 센터",
        "97号路上的罪恶城市民中心": "97번 도로 바이스 시민 센터",
        "东北4号大街上的希罗加油站": "북동 4번 애비뉴 제로 주유소",
        "罪恶膜范": "바이스 바이닐",
        "皮彻路上的恶魔鸡鸡": "피처 로드 포요 디아블로",
        "卡玛德文社区中心": "카마르 데번 커뮤니티 센터",
        "蟹蟹妈妈！": "크로 마마",
        "9号路上的无限大厦": "9번 도로 인피니티 타워",
        "罪恶城艺术中心": "바이스 시티 예술 센터",
        "椋鸟队长理发店": "캡틴 스탈링스 이발소",
        "珊瑚大街上的iron and oak": "코럴 애비뉴 아이언 앤 오크",
        "米里玛车道上的都市传奇": "미리마르 드라이브 어반 레전즈",
        "97号路上的辣妈咖啡厅": "97번 도로 맘마 시타스",
        "西北5号街上的艾米利欧汽车中心": "북서 5번 스트리트 에밀리오스 자동차 센터",
        "邦兹餐吧": "본즈 비스트로",
        "沃石豪斯": "더 워시 하우스",
        "西北11号街上的棕榈酒行": "북서 11번 스트리트 팔미스 주류점",
        "大西洋大街上的oomph": "애틀랜틱 애비뉴 움프",
        "harper simmons法律服务": "하퍼 시먼스 법률 사무소",
        "岛屿之梦船舶租赁": "아일랜드 드림스 보트 대여점",
        "临港大街上的诺兰中心停车场": "하버사이드 애비뉴 놀런 센터 주차장",
        "罪恶城gun and典当": "바이스 시티 총포 및 전당포",
        "布鲁克斯船厂": "브룩스 보트 정비소",
        "海铃大街上的尖头城堡": "시벨 애비뉴 콘 캐슬",
        "劳森报废场": "로슨스 폐품 처리장",
        "draper refinery工厂": "드레이퍼 정제 공장",
        "水库街上的血甜心纹身": "레저보어 스트리트 블러드 슈거 타투",
        "亮晶电子公司": "크리스털 전자제품점",
        "无线电塔": "라디오 송신탑",
        "采石场": "채석장",
        "大西洋大街上的考尔德之家": "애틀랜틱 애비뉴 칼더 하우스",
        "海铃大街上的罪恶戴尔郡供水与污水处理厂": "시벨 애비뉴 바이스데일 상하수도 처리장",
        "月石公路上的农物来": "문스톤 고속도로 번치 농장",
        "科科大道上的康达提斯": "코코 대로 콘다티스",
        "盖尔霍恩大街上的盖尔霍恩户外": "겔혼 애비뉴 겔혼 아웃피터스",
        "西南5号大街上的冷杉庄园资本": "남서 5번 애비뉴 퍼크로프트 캐피털",
        "沃森湾纹身": "왓슨 베이 타투",
        "9号路上的阿尔法大厦": "9번 도로 알파 타워",
        "格伦伍德大街上的自由纹身": "글렌우드 애비뉴 프리덤 타투",
        "圣地亚哥大街上的罪恶城gun and典当": "산티아고 애비뉴 바이스 시티 총포 및 전당포",
        "恶魔鸡鸡": "포요 디아블로",
        "扎克酒行": "잭스 주류점",
        "35号路上的路易斯二手车": "35번 도로 루이스 중고차 매장",
        "florence and公司": "플로렌스 앤 코",
        "戴夫快休": "데이브스 피트 스톱",
        "97号路上的移动通信塔": "97번 도로 통신탑",
        "伦纳德郡治安官办公室": "레너드 카운티 보안관청",
        "松弛果汁工厂": "주스 루스 공장",
        "披萨到家": "홈슬라이스",
        "东北15号街上的鲜萃咖啡": "북동 15번 스트리트 프레스코",
        "西罗亚尔街上的down time咖啡馆": "서부 로얄 스트리트 다운 타임 카페",
        "蝉大街上的哈姆雷特典当行": "시케이다 애비뉴 햄릿 전당포",
        "破竹体育": "포디엄 스포츠",
        "滨海车道上的苏美尔": "쇼어 드라이브 더 수메리안",
        "游戏部落": "게임 호드",
        "蜚语车道上的墨水人鱼": "스커틀벗 드라이브 더 잉크드 머메이드",
        "安柏西亚农场": "앰브로시아 농장",
        "港声车道上的撒哈拉": "하버 사운드 드라이브 사하라",
        "西南10号街上的折扣酒行": "남서 10번 스트리트 디스카운트 주류점",
        "valentin古巴餐厅": "발렌틴스 쿠바 요리점",
        "东北3号街上的阿卡迪亚大厦": "북동 3번 스트리트 아르카디아 타워",
        "电子大道": "일렉트릭 불러바드",
        "德鲁瑟斯州立银行": "드러더스 주립 은행",
        "北罪恶大街上的阿卡迪亚大厦": "북부 바이스 애비뉴 아르카디아 타워",
        "阿泽利亚街上的y酒店": "아젤리아 스트리트 Y 호텔",
        "柯克伍德配送": "커크우드 유통",
        "拉克斯·阿耳忒弥斯高地": "럭스 아르테미스 하이츠",
        "塔拉罗科湖路上的塔拉罗科湖畔度假村": "탈랄로코 호수 로드 탈랄로코 레이크사이드 리조트",
        "弗州木兰路上的砰砰便利店": "스위트베이 로드 파퍼스 편의점",
        "里奇轮胎公司": "리키스 타이어 회사",
        "大西洋大街上的全福银行": "애틀랜틱 애비뉴 플리카",
        "一站酒行": "원 스톱 주류점",
        "哈瑟韦公寓": "해서웨이 아파트",
        "西北4号大街上的脾胃好": "북서 4번 애비뉴 피위스",
        "美杜莎": "라 메두사",
        "ziggy's auto钣金维修店": "지기스 자동차 차체 정비소",
        "97号路上的serrano建材供应": "97번 도로 세라노 건축자재점",
        "米尔波特火车站": "밀포트 기차역",
        "东北5号大街上的名流汽车进口商": "북동 5번 애비뉴 스테이터스 자동차 수입점",
        "杰克逊小路上的特罗曼超市": "잭슨 레인 트롯먼스 슈퍼마켓",
        "海铃大街上的环球石油加油站": "시벨 애비뉴 글로브 오일 주유소",
        "西罗亚尔街上的德里斯科塔": "서부 로얄 스트리트 드리스콜 타워",
        "蜚语车道上的chuck's tackle and shot": "스커틀벗 드라이브 척스 낚시 및 사격용품점",
        "维纳斯健身房": "비너스 피트니스",
        "北边大街上的罪恶海滩警察局": "노스사이드 애비뉴 바이스 비치 경찰서",
        "美洲蒲葵大街上的lpl变电站": "팔메토 애비뉴 LPL 변전소",
        "废弃建筑群": "방치된 건물들",
        "海湾码头公寓": "독 오브 더 베이 콘도",
        "鳄鱼广场": "게이터 플라자",
        "西北7号大街上的法碧奥拉中性沙龙": "북서 7번 애비뉴 파비올라스 남녀 공용 미용실",
        "科瓦乔比咖啡厅与酒吧": "코와초비 카페 앤 바",
        "dawson农场": "도슨 농장",
        "蒙大拿维德公寓": "몬타나 베르데 아파트",
        "满饱珠": "마블스",
        "兰戈斯塔街上的烈火枪行": "랑고스타 스트리트 배러지 총기 용품점",
        "甜蜜泰勒农场": "스위트 테일러 농장",
        "西南5号大街上的全福银行": "남서 5번 애비뉴 플리카 은행",
        "西北15号街上的cooper and sons航运": "북서 15번 스트리트 쿠퍼 앤 선즈 해운",
        "喷漆室": "페이 앤 스프레이",
        "微微素食熟食与烘焙店": "비비스 비건 델리 및 베이커리",
        "35号路上的海滨银行": "35번 도로 쇼어프런트",
        "亚班尼hotel and yacht夜店": "알바니 호텔 및 요트 클럽",
        "法碧奥拉中性沙龙": "파비올라스 남녀 공용 미용실",
        "freightfate货运与仓储公司": "프레이트페이트 화물 및 보관 서비스",
        "阿琳旧货店": "알린스 중고품점",
        "北边大街上的爱知": "노스사이드 애비뉴 아이치",
        "西南8号街上的先锋时尚": "남서 8번 스트리트 오 쿠랑",
        "比里甜": "리커티 스플릿",
        "大西洋大街上的希洛公寓": "애틀랜틱 애비뉴 샤일로 아파트",
        "大西洋大街上的塞维尔塔": "애틀랜틱 애비뉴 세비야 타워",
        "葡萄园车道上的旧廊雪茄": "빈야드 드라이브 올드 스토기스",
        "凯恩杂货店": "케인 식료품점",
        "北溪车道上的黎各便利店": "노스브룩 드라이브 리코스 편의점",
        "97号路上的鲁莫科斯应急服务站69号": "97번 도로 루먹스 응급 서비스 69번 센터",
        "西北2号大街上的vinnie's towing车库": "북서 2번 애비뉴 비니스 견인 차고",
        "c.h.o电器": "C.H.O. 가전제품점",
        "青年大道上的freightfate货运与仓储公司": "엘 호벤 대로 프레이트페이트 화물 및 보관 서비스",
        "南罪恶大街上的international online unlimited银行": "남부 바이스 애비뉴 인터내셔널 온라인 언리미티드",
        "jet set lifestyle摄影工作室": "제트 세트 라이프스타일 사진관",
        "维克托汽车护理": "빅터스 자동차 정비소",
        "35号路上的pedro's patch": "35번 도로 페드로스 패치",
        "兰托礁岛车行": "키 렌토 자동차 정비소",
        "灌篮酒吧": "덩크스 바",
        "卡特矿业公司": "카터 광산 회사",
        "西南3号街上的潮鸽公寓": "남서 3번 스트리트 네오 팔로마 아파트",
        "珊瑚大街上的果汁脑袋": "코럴 애비뉴 피스 헤즈",
        "牛肝菌街上的哈姆雷特工业仓储": "페니 번 스트리트 햄릿 산업용 창고",
        "西北17号街上的keep safe工业仓储": "북서 17번 스트리트 킵 세이프 산업용 창고",
        "西北4号大街上的热雾": "북서 4번 애비뉴 트로픽 헤이즈",
        "海铃大街上的巨人国际": "시벨 애비뉴 골리앗 글로벌",
        "临港大街上的海事法院": "하버사이드 애비뉴 매리타임 코트",
        "西南3号大街上的granger palm苗圃": "남서 3번 애비뉴 그레인저 야자수 묘목장",
        "尚活酒店": "더 하이 라이프 호텔",
        "酒类商店": "주류 판매점",
        "雪松街上的废弃建筑群": "시더 스트리트 방치된 건물들",
        "西溪车道上的罪恶戴尔郡供水与污水处理部门": "웨스트브룩 드라이브 바이스데일 상하수도국",
        "35号路上的凯恩杂货店": "35번 도로 케인 식료품점",
        "海岸线车道上的baller world": "쇼어라인 드라이브 볼러 월드",
        "长廊餐吧": "프롬나드 비스트로",
        "西南4号街上的罪七公寓": "남서 4번 스트리트 바이스 세븐 콘도",
        "628号路上的卷饼大王": "628번 도로 타코 밤",
        "拖网深深": "트롤스 딥",
        "北罪恶大街上的极速探查": "북부 바이스 애비뉴 퀵스코프",
        "东北14号街上的灰质": "북동 14번 스트리트 그레이 매터",
        "罪恶城metro lic办公室": "바이스 시티 지하철 LIC 사무소",
        "大西洋大街上的safespace": "애틀랜틱 애비뉴 세이프스페이스",
        "考特兰德公园网球中心": "코틀랜드 파크 테니스 단지",
        "西罗亚尔街上的plus停车场": "서부 로얄 스트리트 플러스 파킹",
        "70号路上的麦基特里克农场": "70번 도로 맥키트릭 농장",
        "西北8号小街上的多拉多典当行": "북서 8번 플레이스 도라도 전당포",
        "120号路上的卷饼大王": "120번 도로 타코 밤",
        "罪恶城艺术中心地铁站": "바이스 시티 예술 센터 지하철역",
        "cornhill农场": "콘힐 농장",
        "绫香珠宝": "아요카 보석상",
        "塔拉罗科湖畔度假村": "탈랄로코 레이크사이드 리조트",
        "弗兰克货运": "프랭크스 화물 운송",
        "农场": "농장",
        "97号路上的托雷利面包坊": "97번 도로 토레리 브레드",
        "auto shop服务与维修": "자동차 정비 및 수리점",
        "阿圭勒公寓": "아길라르 아파트",
        "穿心纹身": "크로스 마이 하트 타투",
        "农民步道上的jade苗圃": "파머스 워크 제이드 묘목장",
        "海豚车道上的new wave customs and维修": "돌핀 드라이브 뉴 웨이브 커스텀 및 정비소",
        "西北4号大街上的cooper scott shipping公司": "북서 4번 애비뉴 쿠퍼 스콧 해운 회사",
        "北罪恶大街上的手机国度": "북부 바이스 애비뉴 셀폰 존",
        "120号路上的罗恩加油站": "120번 도로 론 주유소",
        "罗拉酒吧": "롤라스 칸티나",
        "煤坞公司": "독 콜 회사",
        "八月山农场": "어거스트 힐 농장",
        "马林车行": "말린 모터스",
        "罪恶戴尔郡供水与污水处理厂": "바이스데일 상하수도 처리장",
        "市中心地铁站": "도심 지하철역",
        "巨人国际": "골리앗 글로벌",
        "德里斯科塔": "드리스콜 타워",
        "西溪车道上的指南针海事": "웨스트브룩 드라이브 컴퍼스 마린",
        "妈妈味道咖啡厅": "라 마드레 카페테리아",
        "施洛特建设": "슐로트 건설",
        "steven strachan建筑公司": "스티븐 스트라칸 건설",
        "脏瑞克摩托车": "더티 릭스 바이크",
        "汤普森大街上的hot panda": "톰슨 애비뉴 핫 판다",
        "超有墨": "하이퍼 잉크",
        "大西洋大街上的菲茨杰拉德": "애틀랜틱 애비뉴 더 피츠제럴드",
        "格里塞特大街上的哈姆雷特废品": "그리제트 애비뉴 햄릿 폐품 처리장",
        "北溪车道上的加勒比美食": "노스브룩 드라이브 캐리비안 퀴진",
        "海滨银行": "쇼어프런트",
        "西北11号小街上的捷诺典当行": "북서 11번 플레이스 제논스 전당포",
        "卓越广场": "엑셀시어 플라자",
        "爱知": "아이치",
        "ron石油": "론 오일",
        "xyz市场": "XYZ 마켓",
        "脾胃好": "피위스",
        "关键线粉刷匠": "키라인 페인팅",
        "东北1号街上的郊区服饰": "북동 1번 스트리트 서브어반",
        "120号路上的黑色雄鹰": "120번 도로 블랙 이글",
        "西北6号街上的獾子数据中心": "북서 6번 스트리트 배저 데이터 센터",
        "芬尼斯特广场": "페네스트라 플라자",
        "嚼个爽": "더 촘프 스톱",
        "特科斯塔tides酒店与水疗馆": "테퀘스타 타이즈 호텔 앤 스파",
        "青年大道上的菲尔武装国度": "엘 호벤 대로 필스 아뮤네이션",
        "97号路上的派克金融中心": "97번 도로 파이커 금융 센터",
        "雷奥奈达州立监狱": "리오나이다 주립 교도소",
        "汤普森大街上的翡翠酒店": "톰슨 애비뉴 더 에메랄드",
        "活力健身房": "다이너믹스 피트니스",
        "donovan banks and公司": "도너번 뱅크스 앤 코",
        "天堂环道上的灌篮酒吧": "파라디소 서클 덩크스 바",
        "博蒙特大街上的千枪万弹！": "보몬트 애비뉴 건즈 어플렌티",
        "日落车道上的美杜莎音乐舞台": "선셋 드라이브 라 메두사 음악 무대",
        "y酒店": "Y 호텔",
        "勒罗伊小店": "리로이스",
        "ormond岛国家海岸警卫队": "오먼드 섬 해안경비대",
        "35号路上的椋鸟队长理发店": "35번 도로 캡틴 스탈링스 이발소",
        "25号路上的阿尔法租赁行": "25번 도로 알파 렌털",
        "西南7号大街上的威利维修中心": "남서 7번 애비뉴 윌리스 정비 센터",
        "郁马卷饼": "유마 타코",
        "sloppy molly船坞牡蛎店": "슬로피 몰리스 부두 굴 요리점",
        "沙滩滨海路上的满潮酒店": "쇼어비치 로드 하이 타이드 호텔",
        "西溪车道上的罪恶城船舶存放与维护设施维修车库": "웨스트브룩 드라이브 바이스 시티 선박 보관 및 정비 시설 수리 차고",
        "兰托礁岛特产店": "키 렌토 카후나",
        "雷奥奈达汽车城": "리오나이다 오토 월드",
        "the侵内酒店": "더 브레이크 인",
        "120号路上的晚宁沙地的常青商场": "120번 도로 웨이닝 샌즈 에버그린 몰",
        "欧米加公园大道上的希罗加油站": "오메가 파크웨이 제로 주유소",
        "库尔特理发店": "커츠 이발소",
        "农民步道上的mala exotic fruit农场": "파머스 워크 말라 열대 과일 농장",
        "阿波罗石料工厂": "아폴로 골재 공장",
        "珊瑚大街上的罗恩加油站": "코럴 애비뉴 론 주유소",
        "美众乳齿象": "마스토돈 U.S.A",
        "日出房车营地": "선라이즈 RV 공원",
        "晚宁沙地警察局": "웨이닝 샌즈 경찰서",
        "威利维修中心": "윌리스 정비 센터",
        "东北5号大街上的庭院酒吧": "북동 5번 애비뉴 안뜰 바",
        "西南5号街上的弗兰克华夫饼": "남서 5번 스트리트 프랭크스 와플",
        "君康药房": "파르마시아 투 살루드",
        "金伯利酒店": "더 킴벌리 호텔",
        "西北26号街上的巴迪废车": "북서 26번 스트리트 버디스 자동차 폐차장",
        "美洲蒲葵大街上的valenten古巴餐厅": "팔메토 애비뉴 발렌텐스 쿠바 요리 전문점",
        "9号路上的罗瓦尔珠宝行": "9번 도로 로발 주얼리",
        "绿叶林克斯乡村俱乐部": "리프 링크스 컨트리 클럽",
        "桦树街上的群铁建筑用品": "버치 스트리트 아이언스 건축자재점",
        "l.t.d.加油站": "L.T.D. 주유소",
        "大西洋大街上的baller world": "애틀랜틱 애비뉴 볼러 월드",
        "西北8号街上的augie会计事务所": "북서 8번 스트리트 오기스 회계 사무소",
        "罪恶城港d、e码头": "바이스 시티 항구 D·E 터미널",
        "黑熊咖啡厅": "블랙 베어 카페",
        "西北8号街上的皮特披萨": "북서 8번 스트리트 피자 피트",
        "格里芬靶场": "그리핀 사격장",
        "97号路上的lpl变电站": "97번 도로 LPL 변전소",
        "塞维尔塔": "세비야 타워",
        "左舷小路上的哈里森港": "포트사이드 레인 해리슨 항구",
        "切斯提蒂大街上的贝尔镇商场": "채스티티 애비뉴 벨빌 상가",
        "小拉斯蒂·威利斯狩猎用品": "러스티 윌리스 주니어 사냥용품점",
        "海牛汽车旅馆": "매너티 모텔",
        "珊瑚大街上的电光獠牙纹身": "코럴 애비뉴 일렉트릭 팽 타투",
        "9号路上的萨雷娜平价商店": "9번 도로 사레나스 할인점",
        "大洋海滩的the haymarket": "오션 비치 헤이마켓",
        "巴伦丁车道上的孔雀湾地铁站": "바렌타인 드라이브 피콕 베이 지하철역",
        "西北4号大街上的小古巴纪念品店": "북서 4번 애비뉴 리틀 쿠바 기념품점",
        "西北4号大街上的发薪日贷款": "북서 4번 애비뉴 급여 담보 대출점",
        "jade苗圃": "제이드 묘목장",
        "马文海事": "마빈스 마린",
        "莫吉托·玫": "모히토 메이스",
        "诺拉": "놀라",
        "北溪车道上的希罗加油站": "노스브룩 드라이브 제로 주유소",
        "尖头城堡": "콘 캐슬",
        "阿米尼塔路上的快钱发薪日贷款": "아미니타 로드 퀵 벅 페이데이 론",
        "water treatment plant仓库": "수처리장 창고",
        "克罗基特道上的罗宾森烘焙": "크로켓 테라스 로빈슨스 베이커리",
        "詹贾克汽修厂": "잔작스 차고",
        "阿德勒之家": "아들러 하우스",
        "罪七公寓": "바이스 세븐 콘도",
        "杰克叔叔酒行": "엉클 잭스 주류점",
        "市政金属": "뮤니시펄 메탈스",
        "北边大街上的红棕榈公寓": "노스사이드 애비뉴 크림슨 팜스 콘도",
        "大西洋大街上的basica living": "애틀랜틱 애비뉴 바시카 리빙",
        "海滨银行总部": "쇼어프런트 본사",
        "长船车道上的沃森湾纹身": "롱십 드라이브 왓슨 베이 타투",
        "火烈鸟公园路上的watkins公园": "플라밍고 파크웨이 왓킨스 공원",
        "热力滑移卡丁车场": "핫 스키즈 고카트장",
        "法院地铁站": "법원 지하철역",
        "日落车道上的美杜莎": "선셋 드라이브 라 메두사",
        "628号路上的希罗加油站": "628번 도로 제로 주유소",
        "three needles recreation区域": "스리 니들스 휴양지",
        "斯雷特拖车公司": "슬레이터 견인 회사",
        "深渊礁岛州立公园": "아비스모 키 주립공원",
        "洋声路上的考特兰德公园网球中心": "오션 사운드 로드 코틀랜드 파크 테니스 단지",
        "第一脚尖": "퍼스트 포인트",
        "dolly and darrell zimmermann停车场": "돌리 앤 대럴 짐머만 주차장",
        "hamlet traders当铺": "햄릿 트레이더스 전당포",
        "redlands农场": "레드랜즈 농장",
        "海滨大街上的dream style": "쇼어프런트 애비뉴 드림 스타일",
        "traders union industrial用品": "트레이더스 유니언 산업용품점",
        "瑟夫赛德车道上的兰托礁岛特产店": "서프사이드 드라이브 키 렌토 카후나",
        "埃内斯托典当行": "에르네스토스 전당포",
        "西北17号街上的德尔加多家庭实业": "북서 17번 스트리트 델가도 앤 선즈",
        "全闪耀": "올 댓 글리터스",
        "行政区": "더 버러",
        "汤普森大街上的隆班银行": "톰슨 애비뉴 LOM 은행",
        "沿海水路补给": "워터웨이 해안 용품점",
        "9号路上的隆班银行": "9번 도로 LOM 은행",
        "血甜心纹身": "블러드 슈거 타투",
        "日落车道上的拖网深深": "선셋 드라이브 트롤스 딥",
        "厚颜叛徒音乐台": "더 치키 뮤티니어 음악 판매대",
        "cellerica empowerment中心": "셀레리카 역량 강화 센터",
        "海事法院": "매리타임 코트",
        "馋西施": "체이시스",
        "汤普森大街上的洛可可·瑞奇": "톰슨 애비뉴 로코코 리치",
        "克莱尔造型": "헤어 바이 클레어",
        "罪恶城机场村地铁站": "바이스 시티 공항 빌리지 지하철역",
        "宝剑三纹身": "트와 포냐 타투",
        "费鲁乔·图齐": "페루초 투치",
        "南康宁翰车道上的chang thai and寿司店": "남부 커닝햄 드라이브 창 타이 앤 스시",
        "挑这捡那": "디스 댓",
        "希斯克里夫高地": "히스클리프 하이츠",
        "尤卡坦小巷上的lado del rio公寓酒店": "유카탄 코트 라도 델 리오 아파트호텔",
        "628号路上的24-7加油站": "628번 도로 24-7 주유소",
        "new wave customs and维修": "뉴 웨이브 커스텀 및 정비소",
        "快感歌舞": "딜라이츠 카바레",
        "备得倍汽车维修店": "고잉 스페어 자동차 정비소",
        "35号路上的联合糖晶糖厂": "35번 도로 얼라이드 크리스털 제당 공장",
        "东北2号街上的子午线公寓": "북동 2번 스트리트 메리디언 아파트",
        "东北5号大街上的罪恶膜范": "북동 5번 애비뉴 바이스 바이닐",
        "双子星大厦": "제미니 타워",
        "得露泳衣": "델루지 수영복",
        "trailings输送带隧道": "트레일링스 컨베이어 터널",
        "加泰罗尼亚路上的爱满奇": "카탈란 웨이 러브먼치",
        "icegem diamonds and钟表店": "아이스젬 다이아몬드 및 시계",
        "长船车道上的皇后冰淇淋": "롱십 드라이브 퀸스 크림",
        "兰托礁岛警察局": "키 렌토 경찰서",
        "坟场纹身": "본야드 타투",
        "鳄鱼王冒险高尔夫": "킹 게이터 어드벤처 골프",
        "警方扣押车辆停车场": "경찰 압류 차량 보관소",
        "breeze铺路工程": "브리즈 포장 공사",
        "达尔欢购": "데일스 숍웰",
        "好哒仓储批发": "라이토 캐시 앤 캐리",
        "农物来": "번치 농장",
        "mariana餐厅": "마리아나스 카페테리아",
        "软木塞酒行": "코크드 와인 뱅크",
        "fonseca广场": "폰세카 플라자",
        "183号路上的豪氏乳业": "183번 도로 하우 낙농장",
        "黑点纹身": "블랙 스폿 타투",
        "西罗亚尔街上的河畔瓦尔德玛": "서부 로얄 스트리트 발데마르 온 더 리버",
        "9号路上的sanders废物回收": "9번 도로 샌더스 폐품 처리장",
        "西南5号大街上的阿拉利亚广场": "남서 5번 애비뉴 아랄리아 코트",
        "哈姆雷特旧衣店": "햄릿 중고품점",
        "orquidea咖啡馆": "카페 오르키데아",
        "南康宁翰车道上的里米尼商场": "남부 커닝햄 드라이브 리미니 몰",
        "powell's construction and lumber用品供应": "파월스 건축 및 목재 용품점",
        "卡贝加街上的比里甜": "카베가 스트리트 리커티 스플릿",
        "南罪恶大街上的无疆国家银行": "남부 바이스 애비뉴 신프론테라 국립은행",
        "西北10号大街上的发薪日贷款店": "북서 10번 애비뉴 급여일 대출점",
        "维拉罗塔车道上的加油站": "벨라 로타 드라이브 주유소",
        "米里玛车道上的阿琳旧货店": "미리마르 드라이브 알린스 중고품점",
        "天鹅绒棕榈行政汽车旅馆": "벨벳 팜 이그제큐티브 모텔",
        "35号路上的罗恩加油站": "35번 도로 론 주유소",
        "长船车道上的鱼钩佬鱼饵店": "롱십 드라이브 후커스 낚시 미끼점",
        "德尔菲诺环道上的双子星大厦": "델피노 서클 제미니 타워",
        "爱满奇": "러브먼치",
        "西北4号大街上的市中心地铁站": "북서 4번 애비뉴 도심 지하철역",
        "珊瑚大街上的clip and fade": "코럴 애비뉴 클립 앤 페이드",
        "西北3号街上的萨菲亚餐厅": "북서 3번 스트리트 사피아 레스토랑",
        "滨海车道上的海景酒店": "쇼어 드라이브 오션 뷰 호텔",
        "林荫购物中心": "셰이디 그로브 몰",
        "鲁莫科斯应急服务站69号": "루먹스 응급 서비스 69번 센터",
        "lado del rio公寓酒店": "라도 델 리오 아파트호텔",
        "蜚语车道上的关键线粉刷匠": "스커틀벗 드라이브 키라인 페인팅",
        "25号路上的垃圾转运服务、填埋与回收设施": "25번 도로 웨이스트 트랜스퍼 서비스 매립 및 재활용 시설",
        "罪恶城港办公楼": "바이스 시티 항구 사무동",
        "sauerbrey's plumbing服务与配件": "사워브리스 배관 서비스 및 부품",
        "拉维莱特": "라 빌레트",
        "西北4号大街上的阿莱雅咖啡厅": "북서 4번 애비뉴 알레하스 카페",
        "坚毅路上的water treatment plant仓库": "퍼시스턴스 로드 수처리장 창고",
        "里科·赫胥黎酒店": "리코 헉슬리 호텔",
        "弗兰克汽车护理": "프랭크스 오토케어",
        "183号路上的希罗加油站": "183번 도로 제로 주유소",
        "西北17号街上的奥洛夫物流": "북서 17번 스트리트 오를로프 물류",
        "东北14号街上的westview汽车公司": "북동 14번 스트리트 웨스트뷰 모터스",
        "罪恶城典当": "바이스 시티 전당포",
        "西北15号街上的sawyer's diving and废物回收": "북서 15번 스트리트 소이어스 잠수 및 인양",
        "家之豪华公寓": "지아 고급 콘도",
        "壮胆酒行": "더치 커리지",
        "福食市场": "블레스드 식료품점",
        "千枪万弹！": "건즈 어플렌티",
        "桃棕榈车道上的兰托礁岛canoes and kayaks": "피치 팜 드라이브 키 렌토 카누 및 카약",
        "buck珠宝店与当铺": "벅스 보석점 및 전당포",
        "果汁脑袋": "피스 헤즈",
        "the harrelson建筑": "더 해럴슨 빌딩",
        "维洛菲诺车道上的傍湾区阁楼公寓": "벨로 피노 드라이브 베이사이드 로프트 콘도",
        "西南4号街上的血寨之声录音室": "남서 4번 스트리트 사운드 포 사운드 녹음 스튜디오",
        "傍湾车道上的满饱珠": "베이사이드 드라이브 마블스",
        "西南8号大街上的福坡汽配": "남서 8번 애비뉴 FUPO 자동차 부품점",
        "雷奥奈达carrier仓储区": "리오나이다 캐리어 창고",
        "西北13号街上的扎克酒行": "북서 13번 스트리트 잭스 주류점",
        "拉蒙杂货店": "라몬스 식료품점",
        "down time咖啡馆": "다운 타임 카페",
        "渴狼酒吧": "더 서스티 울프",
        "45号路上的farmer scrumpy's red apple果园": "45번 도로 파머 스크럼피스 레드 애플 과수원",
        "西南8号街上的德莫拉酒铺tiki酒吧": "남서 8번 스트리트 보데가 데 모라 티키 바",
        "北溪车道上的丽人沙龙": "노스브룩 드라이브 살롱 벨",
        "巴克溪乡村商店": "벅 크리크 컨트리 스토어",
        "木兰路上的甜蜜泰勒农场": "매그놀리아 로드 스위트 테일러 농장",
        "西北1号街上的蒙大拿维德公寓": "북서 1번 스트리트 몬타나 베르데 아파트",
        "青年大道上的罪恶城metro lic办公室": "엘 호벤 대로 바이스 시티 지하철 LIC 사무소",
        "chang thai and寿司店": "창 타이 앤 스시",
        "大西洋大街上的潟湖": "애틀랜틱 애비뉴 라군",
        "罪恶城海洋馆": "바이스 시티 해양수족관",
        "june进出口公司": "준 수출입 회사",
        "西北8号大街上的罪恶城医院": "북서 8번 애비뉴 바이스 시티 병원",
        "美洲蒲葵大街上的希罗加油站": "팔메토 애비뉴 제로 주유소",
        "西南1号大街上的林荫购物中心": "남서 1번 애비뉴 셰이디 그로브 몰",
        "巴迪废车": "버디스 자동차 폐차장",
        "皇后冰淇淋": "퀸스 크림",
        "183号路上的卷饼大王": "183번 도로 타코 밤",
        "旧堡路上的大草泽游客中心": "올드 포트 로드 그래스리버스 방문자 센터",
        "西北8号小街上的草钩纹身": "북서 8번 플레이스 그래스훅 타투",
        "旋风": "코일",
        "西北8号大街上的白沙珠宝典当店": "북서 8번 애비뉴 화이트 샌드 귀금속 전당포",
        "米里玛车道上的壮胆酒行": "미리마르 드라이브 더치 커리지",
        "东北2号街上的面包师的烤架": "북동 2번 스트리트 더 베이커스 랙",
        "美洲蒲葵大街上的火力倾销": "팔메토 애비뉴 빅 샷츠",
        "西罗亚尔街上的共享办公": "서부 로얄 스트리트 코스페이스",
        "海岸线车道上的海岸线市场": "쇼어라인 드라이브 쇼어라인 마켓",
        "海湾街上的罪恶城港d、e码头": "걸프 스트리트 바이스 시티 항구 D·E 터미널",
        "西北2号大街上的百轮炸街改装": "북서 2번 애비뉴 라이드아웃 커스텀",
        "汤普森大街上的大洋海滩酒行": "톰슨 애비뉴 오션 비치 주류점",
        "北康宁翰车道上的火山咖啡公司": "북부 커닝햄 드라이브 볼케이노 커피 회사",
        "cooper and sons航运": "쿠퍼 앤 선즈 해운",
        "watson marina boat维修": "왓슨 마리나 보트 정비소",
        "蓝宝石酒店": "호텔 사파이어",
        "cash flow发薪日贷款": "캐시 플로 페이데이 론",
        "西北17号街上的松弛果汁工厂": "북서 17번 스트리트 주스 루스 공장",
        "404号路上的荒原越野": "404번 도로 웨이스트랜드 오프로드",
        "穿城区快剪": "크로스타운 컷츠",
        "繁缕街上的powell's construction and lumber用品供应": "칙위드 스트리트 파월스 건축 및 목재 용품점",
        "西北8号大街上的残墨纹身公司": "북서 8번 애비뉴 잉컴플리트 타투",
        "格雷丝大街上的好好造型": "그레이스 애비뉴 어 베터 유",
        "32号路上的rodger牧场与射击场": "32번 도로 로저스 목장 및 사격장",
        "183号路上的巨人国际生产场地": "183번 도로 골리앗 글로벌 생산 시설",
        "大西洋大街上的达阵区": "애틀랜틱 애비뉴 엔드존",
        "埃斯卡莱拉街上的大洋海湾公寓": "에스칼레라 스트리트 오션 베이 아파트",
        "石斑鱼小路上的兰托礁岛车行": "그루퍼 레인 키 렌토 자동차 정비소",
        "临港大街上的托雷利面包坊": "하버사이드 애비뉴 토레리 브레드",
        "morell农场": "모렐 농장",
        "柏树刘易斯村": "엘우드 루이스 빌리지",
        "岩枫大街上的安柏西亚农场and安柏西亚谷物供应": "시커모어 애비뉴 앰브로시아 농장 및 곡물 공급소",
        "临港大街上的披萨到家": "하버사이드 애비뉴 홈슬라이스",
        "猛受谷": "파워 바텀스",
        "卢克雷西娅律师事务所": "루크레시아 법률 그룹",
        "贝尔镇商场": "벨빌 상가",
        "弗兰克华夫饼": "프랭크스 와플",
        "雷奥奈达highway patrol": "리오나이다 고속도로 순찰대",
        "米里玛车道上的穿城区快剪": "미리마르 드라이브 크로스타운 컷츠",
        "科科大道上的卢奇亚诺": "코코 대로 루치아노스",
        "东北3号大街上的新阿瓦隆公寓": "북동 3번 애비뉴 뉴 아발론 아파트",
        "听觉专家": "오럴 엑스퍼트",
        "弗州木兰路上的鹈鹕谷游客中心": "스위트베이 로드 펠리컨 밸리 방문자 센터",
        "蝉大街上的卓越广场": "시케이다 애비뉴 엑셀시어 플라자",
        "查菲尔德仓储物流公司": "챗필드 보관 및 물류",
        "饥渴海狸便利店": "이거 비버 익스프레스",
        "voyages航运": "보야지스 해운",
        "血寨之声录音室": "사운드 포 사운드 녹음 스튜디오",
        "红棕榈公寓": "크림슨 팜스 콘도",
        "尖顶剧院": "스파이어 극장",
        "帅披": "슬링어",
        "404号路上的亨德森医疗中心": "404번 도로 헨더슨 의료 센터",
        "樱桃风暴": "더 체리 파퍼",
        "东北5号大街上的美众乳齿象": "북동 5번 애비뉴 마스토돈 U.S.A",
        "马里亚纳郡治安官办公室": "마리아나 카운티 보안관청",
        "北罪恶大街上的down town当铺": "북부 바이스 애비뉴 다운타운 전당포",
        "河畔瓦尔德玛": "발데마르 온 더 리버",
        "西南3号大街上的施洛特建设": "남서 3번 애비뉴 슐로트 건설",
        "9号路上的斯科普兄弟回收": "9번 도로 스코르펜 브라더스 재활용 센터",
        "罪恶城市民中心": "바이스 시민 센터",
        "拉卡斯卡拉汽车旅馆": "라 카스카라 모텔",
        "胖鸽餐厅": "라스 팔로마스 식당",
        "雷奥奈达industrial服务": "리오나이다 산업 서비스",
        "里米尼商场": "리미니 몰",
        "牙买加象牙塔": "더 자메이카 아이보리 타워스",
        "西北11号小街上的宝剑三纹身": "북서 11번 플레이스 트와 포냐 타투",
        "傍湾车道上的佩嘉西residences南楼": "베이사이드 드라이브 페가시 레지던스 남쪽 타워",
        "farmer scrumpy's red apple果园": "파머 스크럼피스 레드 애플 과수원",
        "德莫拉酒铺tiki酒吧": "보데가 데 모라 티키 바",
        "梅扎塞加意式咖啡": "메차세가 에스프레소",
        "路易斯二手车": "루이스 중고차 매장",
        "汤普森大街上的披萨到家": "톰슨 애비뉴 홈슬라이스",
        "国家海岸警卫队": "해안경비대",
        "海岸线车道上的全闪耀": "쇼어라인 드라이브 올 댓 글리터스",
        "罪恶城警察局": "바이스 시티 경찰서",
        "西南4号街上的柏树刘易斯村": "남서 4번 스트리트 엘우드 루이스 빌리지",
        "和谐车道上的cellerica empowerment中心": "하모니 드라이브 셀레리카 역량 강화 센터",
        "珍珠屋发廊": "펄 하우스 미용실",
        "蝉大街上的红杉剧院": "시케이다 애비뉴 세쿼이아 극장",
        "罪恶海滩警察局": "바이스 비치 경찰서",
        "404号路上的盖尔霍恩赛车公园": "404번 도로 겔혼 모터스포츠 공원",
        "watkins公园": "왓킨스 공원",
        "来一口": "그러비스",
        "西南7号大街上的罪恶城军火": "남서 7번 애비뉴 바이스 시티 총포상",
        "harper公寓": "하퍼 아파트",
        "草钩纹身": "그래스훅 타투",
        "德拉莫尔车道上的绿叶林克斯乡村俱乐部与高尔夫球场": "델라모어 드라이브 리프 링크스 컨트리 클럽 및 골프장",
        "索尔变速专家": "솔스 변속기 전문점",
        "珊瑚大街上的doctor froogal": "코럴 애비뉴 닥터 프루걸",
        "vortex and percy杂货店": "보텍스 앤 퍼시스 잡화점",
        "海滨大街上的罪恶黑墨纹身": "쇼어프런트 애비뉴 바이스 잉크 타투",
        "西南6号大街上的佳品船舶深度清洁": "남서 6번 애비뉴 그란 칼리다드 엔 보트 디테일링",
        "东北4号大街上的罪恶城典当": "북동 4번 애비뉴 바이스 시티 전당포",
        "吉欧迪餐厅": "주디스 식당",
        "大西洋大街上的拉里潟湖": "애틀랜틱 애비뉴 래리스 라군",
        "贪婪石油": "애버리스 석유",
        "罪恶城赌场": "바이스 시티 카지노",
        "名流汽车进口商": "스테이터스 자동차 수입점",
        "船之形": "십 셰이프스",
        "西北8号小街上的妈妈味道咖啡厅": "북서 8번 플레이스 라 마드레 카페테리아",
        "维洛菲诺车道上的杰克叔叔酒行": "벨로 피노 드라이브 엉클 잭스 주류점",
        "埃默里大街上的24-7": "에머리 애비뉴 24-7",
        "paradise房车营地与露营地": "파라다이스 RV 공원 및 캠핑장",
        "卷饼大王": "타코 밤",
        "超宝贵！市场": "수페르프레시오스 마켓",
        "塞壬宝箱": "더 사이렌스 체스트",
        "当品藏货": "폰 스태시",
        "联合糖晶精炼厂": "얼라이드 크리스털 정제소",
        "自由纹身": "프리덤 타투",
        "电站路上的环球石油鹈鹕谷页岩开采压裂设施": "파워스테이션 로드 글로브 오일 펠리컨 밸리 셰일 채굴 시설",
        "盖尔霍恩港警察局": "포트 겔혼 경찰서",
        "阿尔法运动": "알파 스포츠",
        "罗瓦尔珠宝行": "로발 주얼리",
        "泽克玩意": "지크스 전자기기점",
        "卡波电器": "카포 가전제품점",
        "西南4号街上的罗恩加油站": "남서 4번 스트리트 론 주유소",
        "罗恩加油站": "론 주유소",
        "岩枫大街上的vortex and percy杂货店": "시커모어 애비뉴 보텍스 앤 퍼시스 잡화점",
        "西南5号大街上的donovan banks and公司": "남서 5번 애비뉴 도너번 뱅크스 앤 코",
        "尤卡坦小巷上的佩妮·豪斯": "유카탄 코트 페니 하우스",
        "萨布罗萨湖": "라 바카 사브로사",
        "残墨纹身公司": "잉컴플리트 타투",
        "盖尔霍恩港的火车站": "포트 겔혼 기차역",
        "safe hands commercial仓储": "세이프 핸즈 상업용 보관소",
        "pierson农场": "피어슨 농장",
        "人字拖之家": "플립 플롭 하우스",
        "埃斯卡莱拉街上的巫毒提基": "에스칼레라 스트리트 부두 티키",
        "水库街上的里奇轮胎公司": "레저보어 스트리트 리키스 타이어 회사",
        "佩顿报废场中心": "페이튼스 폐품 처리장",
        "蓝庄": "블루 햄릿",
        "oldcross农场": "올드크로스 농장",
        "巫毒提基": "부두 티키",
        "hillcroft pasture格里森preparation设施": "힐크로프트 패스처 그레이슨 준비 시설",
        "cooper scott shipping公司": "쿠퍼 스콧 해운 회사",
        "paul fisher and sons海鲜店": "폴 피셔 앤 선즈 해산물점",
        "西北3号街上的bienvenidos小超市": "북서 3번 스트리트 비엔베니도스 미니마트",
        "西南8号大街上的朱丽叶·特伦斯公寓": "남서 8번 애비뉴 줄리엣 테런스 아파트",
        "汤普森大街上的挑这捡那": "톰슨 애비뉴 디스 댓",
        "福巴纹身": "푸바 타투",
        "罗布斯塔咖啡屋": "로부스타 커피 하우스",
        "典当与枪械": "폰 앤 건",
        "盖尔霍恩游艺集市": "겔혼 유원지",
        "洛可可·瑞奇": "로코코 리치",
        "ron oil便利店": "론 오일 편의점",
        "西南8号街上的烘小点": "남서 8번 스트리트 로스 보요스",
        "百轮炸街改装": "라이드아웃 커스텀",
        "日落车道上的雷奥奈达兰托礁岛小超市": "선셋 드라이브 리오나이다 키 렌토 미니마트",
        "西南6号大街上的sago palm建筑公司": "남서 6번 애비뉴 사고 팜 건설",
        "大尊爵酒店公寓健身房": "그랜드 머제스틱 아파트호텔 헬스장",
        "热雾": "트로픽 헤이즈",
        "granger palm苗圃": "그레인저 야자수 묘목장",
        "克罗基特道上的幻想": "크로켓 테라스 이마지나치오네",
        "辣妈咖啡厅": "맘마 시타스",
        "上岸纪念品": "워시드 어쇼어 기념품점",
        "森林磨坊路上的恶魔鸡鸡": "포레스트 밀 로드 포요 디아블로",
        "傍湾区阁楼公寓": "베이사이드 로프트 콘도",
        "弗州木兰路上的卡普里火车站": "스위트베이 로드 카프리 기차역",
        "青年大道上的狗兄弟纹身工作室": "엘 호벤 대로 도그하우스 타투 스튜디오",
        "塔拉罗科湖路上的芬恩小餐馆与鱼饵": "탈랄로코 호수 로드 핀스 식당 및 낚시 미끼점",
        "潮鸽公寓": "네오 팔로마 아파트",
        "雷吉家庭灵魂美食": "레지스 패밀리 소울 푸드",
        "罪恶戴尔郡供水与污水处理部门": "바이스데일 상하수도국",
        "西北4号大街上的中心商场": "북서 4번 애비뉴 센트로 쇼핑몰",
        "烈火枪行": "배러지 총기 용품점",
        "阿莱雅咖啡厅": "알레하스 카페",
        "潜水用品": "다이빙 용품점",
        "发薪日贷款店": "급여일 대출점",
        "日落车道上的兰托礁岛警察局": "선셋 드라이브 키 렌토 경찰서",
        "埃斯塔克之家": "메종 에스타크",
        "罪恶城manatees全福银行field体育场": "바이스 시티 매너티스 플리카 필드 경기장",
        "爆盖": "파핀 캡스",
        "兰托礁岛canoes and kayaks": "키 렌토 카누 및 카약",
        "共享办公": "코스페이스",
        "新码头广场": "뉴 키 플라자",
        "404号路上的鞋部落": "404번 도로 위 해브 슈즈",
        "大西洋大街上的卡利克": "애틀랜틱 애비뉴 칼리크",
        "典当城": "폰 시티",
        "汤普森大街上的软木塞酒行": "톰슨 애비뉴 코크드 와인 뱅크",
        "ripe pick'ns农场": "라이프 피킨스 농장",
        "juliet terrence公寓": "줄리엣 테런스 아파트",
        "9号路上的blanc and giroux": "9번 도로 블랑 앤 지루",
        "淌墨": "레이인 잉크",
        "联合路上的图罗德混凝土公司": "유니언 로드 튜로 블록 회사",
        "404号路上的艾弗里典当": "404번 도로 에이버리 전당포",
        "13号包房": "팔러 13호",
        "罪恶戴尔郡消防救援站35号": "바이스데일 카운티 35번 소방 구조대",
        "97号路上的罪恶戴尔郡消防救援站35号": "97번 도로 바이스데일 카운티 35번 소방 구조대",
        "科科大道上的拉克斯·阿耳忒弥斯高地": "코코 대로 럭스 아르테미스 하이츠",
        "艾弗里典当": "에이버리 전당포",
        "西南4号街上的13号包房": "남서 4번 스트리트 팔러 13호",
        "25号路上的joyeria empenos": "25번 도로 호예리아 엠페뇨스",
        "科科大道上的拉克斯·阿波罗高地": "코코 대로 럭스 아폴로 하이츠",
        "宾友": "빔유",
        "北罪恶大街上的九幺九": "북부 바이스 애비뉴 NINE1NINE",
        "朱丽叶·特伦斯公寓": "줄리엣 테런스 아파트",
        "卡利克": "칼리크",
        "西南3号大街上的joyeria empenos": "남서 3번 애비뉴 호예리아 엠페뇨스",
        "北边大街上的沃石豪斯": "노스사이드 애비뉴 더 워시 하우스",
        "吃透！": "치도",
        "蔻嘉利": "코브가리",
        "九幺九": "NINE1NINE",
        "砰砰1号公寓": "뱀1 콘도미니엄",
        "东南3号街上的砰砰1号公寓": "남동 3번 스트리트 뱀1 콘도미니엄",
        "西北4号大街上的君康药房": "북서 4번 애비뉴 파르마시아 투 살루드",
        "图罗德混凝土公司": "튜로 블록 회사",
        "西南13号街上的亮晶电子公司": "남서 13번 스트리트 크리스털 전자제품점",
        "中伦纳德郡": "레너드 카운티 중부",
        "金合欢街上的大乔靓车": "아카시아 스트리트 빅 조스 오토 글로우",
        "盖尔霍恩大街上的布鲁克斯船厂": "겔혼 애비뉴 브룩스 보트 정비소",
        "克里奥罗路上的雷奥奈达carrier仓储区": "크리오요 웨이 리오나이다 캐리어 창고",
        "美国9号公路上的大佬保龄球": "미국 국도 9호선 킹핀 볼링장",
        "翡翠泉的24-7超市": "에메랄드 스프링스 24-7 슈퍼마켓",
        "布什瓦克路上的日出房车营地": "부시왝 로드 선라이즈 RV 공원",
        "西北3号大街与西北5号街交叉口的住宅": "북서 3번 애비뉴와 북서 5번 스트리트 교차로 모퉁이 주택",
        "葡萄街与大西洋大街之间的车库": "그레이프 스트리트와 애틀랜틱 애비뉴 사이 차고",
        "美国70号公路上的安柏西亚畜牧农场": "미국 국도 70호선 앰브로시아 가축 농장",
        "青年大道上的卡玛德文社区中心": "엘 호벤 대로 카마르 데번 커뮤니티 센터",
        "太阳带公路上的三巡酒行": "선벨트 고속도로 스리 시츠 주류점",
        "西北10号大街上、西北12号街与西北13号街之间的住宅": "북서 10번 애비뉴 북서 12번 스트리트와 북서 13번 스트리트 사이 주택",
        "湿人湾的岛屿": "웻맨 베이 섬들",
        "盖尔霍恩大街旁的住宅": "겔혼 애비뉴 주택 인근",
        "湾点路尽头的住宅": "베이포인트 로드 끝에 있는 주택",
        "西南3号大街上、希罗加油站旁的住宅": "제로 주유소 옆 남서 3번 애비뉴 주택",
        "大西洋大街上的海牛汽车旅馆": "애틀랜틱 애비뉴 매너티 모텔",
        "米里玛车道上的baptiste食品仓库": "미리마르 드라이브 밥티스트 식료품 창고",
        "盖尔霍恩大街上的拉卡斯卡拉汽车旅馆": "겔혼 애비뉴 라 카스카라 모텔",
        "27号路旁的高尔夫球场": "27번 도로 골프장 인근",
        "鹿皮沼泽": "벅스킨 습지",
        "从32号路岔出的私人道路": "32번 도로 사유 도로 인근",
        "奥科拉路上的帕尔默渔业": "오콜라 웨이 파머 수산",
        "栗子车道上的磨坊站雷达基地": "체스트넛 드라이브 밀 스테이션 레이더 기지",
        "波南萨": "보난자",
        "贝尔镇的农家妙药农用设备与货运维修店": "벨빌 팜픽스 농기계 및 운반 장비 정비소",
        "大洋海滩": "오션 비치",
        "蝉大街上的哈姆雷特惩教所": "시케이다 애비뉴 햄릿 교정시설",
        "波南萨的卡特矿业公司": "보난자 카터 광산 회사",
        "绿叶林克斯": "리프 링크스",
        "西罪恶戴尔郡": "바이스데일 카운티 서부",
        "塔拉罗科湖路旁的私人院落": "탈랄로코 호수 로드 사유지 단지 인근",
        "零英里空军基地": "마일 제로 비행장",
        "特科斯塔度假村": "테퀘스타 리트리트",
        "盖尔霍恩港": "포트 겔혼",
        "西北马里亚纳郡": "마리아나 카운티 북서부",
        "格里森": "그레이슨",
        "鲁莫科斯郡西部": "루먹스 카운티 서부",
        "沃森湾": "왓슨 베이",
        "南凯莉郡": "켈리 카운티 남부",
        "东凯莉郡": "켈리 카운티 동부",
        "南风": "사우스윈드",
        "安柏西亚": "앰브로시아",
        "大草泽": "그래스리버스",
        "华盛顿海滩": "워싱턴 비치",
        "中凯莉郡": "켈리 카운티 중부",
        "南区": "사우스사이드",
        "罪恶戴尔郡": "바이스데일 카운티",
        "葛洛丽亚纳礁岛": "글로리아나 키",
        "卡拉加山地公园": "칼라가산 공원",
        "岩脊区": "록리지",
        "罪恶城国际机场": "바이스 시티 국제공항",
        "哈姆雷特": "햄릿",
        "卡普里": "카프리",
        "傍湾区": "베이사이드",
        "穿城区": "크로스타운",
        "米尔波特": "밀포트",
        "罪恶城港": "바이스 시티 항구",
        "东鲁莫科斯郡": "루먹스 카운티 동부",
        "加泰罗尼亚礁岛": "카탈란 키",
        "理查德倍邦州立公园": "리처드 베어본 주립공원",
        "大围栏": "스톡야드",
        "贝尔镇": "벨빌",
        "特科斯塔": "테퀘스타",
        "东南马里亚纳郡": "마리아나 카운티 남동부",
        "沃克斯曼岛": "왁스먼 섬",
        "凯莉郡": "켈리 카운티",
        "小古巴": "리틀 쿠바",
        "西南马里亚纳郡": "마리아나 카운티 남서부",
        "西凯莉郡": "켈리 카운티 서부",
        "鲁莫科斯郡中部": "루먹스 카운티 중부",
        "马里亚纳郡": "마리아나 카운티",
        "巴尔塞罗": "발세로",
        "珍珠区": "라 페를",
        "伦纳德郡": "레너드 카운티",
        "萨尔顿": "솔턴",
        "北凯莉郡": "켈리 카운티 북부",
        "鲁莫科斯郡": "루먹스 카운티",
        "晚宁沙地": "웨이닝 샌즈",
        "罪恶海滩": "바이스 비치",
        "南罪恶戴尔郡": "바이스데일 카운티 남부",
        "西北9号大街与东北13号街的交叉口": "북서 9번 애비뉴 및 북동 13번 스트리트 교차로",
        "太阳带公路与卡里普索大街的交叉口": "선벨트 고속도로 및 칼립소 애비뉴 교차로",
        "70号路与35号路的交叉口": "70번 도로 및 35번 도로 교차로",
        "404 号路上的 24-7": "404번 도로 24-7",
        "97号路上的serrano建材供应店": "97번 도로 세라노 건축자재점",
        "[道路名称未识别]上的安柏西亚农场": "[도로명 인식 불가] 앰브로시아 농장",
        "atlantic avenue上的safe space": "애틀랜틱 애비뉴 세이프스페이스",
        "大西洋大街上的safe space": "애틀랜틱 애비뉴 세이프스페이스",
        "大西洋大街上的 safe space": "애틀랜틱 애비뉴 세이프스페이스",
        "，大西洋大街上的 safe space": "애틀랜틱 애비뉴 세이프스페이스",
        "全福银行": "플리카 은행",
        "葡萄街": "그레이프 스트리트",
        "大西洋大街": "애틀랜틱 애비뉴"
    }
})
    function koExact(value, domain) {
        const raw = value === undefined || value === null ? "" : String(value)
        const key = raw.trim().replace(/\s+/g, " ").toLowerCase()
        const table = koDisplayTerms[domain] || {}
        if (Object.prototype.hasOwnProperty.call(table, key)) return table[key]
        const extra = koExtraTerms[domain] || {}
        if (Object.prototype.hasOwnProperty.call(extra, key)) return extra[key]
        const project = koProjectTerms[domain] || {}
        if (Object.prototype.hasOwnProperty.call(project, key)) return project[key]
        const aliases = koHudAliases[domain] || {}
        if (Object.prototype.hasOwnProperty.call(aliases, key)) return aliases[key]
        const reviewed = koReviewedTerms[domain] || {}
        return Object.prototype.hasOwnProperty.call(reviewed, key) ? reviewed[key] : raw
    }
    function koHudAge(value) {
        const key = String(value || "").trim().toLowerCase()
            .replace(/[０-９]/g, ch => String(ch.charCodeAt(0)-0xff10))
            .replace(/[。！？.!?]+$/, "").trim()
        let m = key.match(/^(?:约|約|大约|大約)?\s*(\d{1,3})\s*(?:厘米|公分|cm)$/i)
        if (m) return (/^(约|約|大约|大約)/.test(key) ? "약 " : "") + m[1] + "cm"
        m = key.match(/^(?:约|約|大约|大約)?\s*(\d)\s*(?:英尺|英呎|')\s*(\d{1,2})\s*(?:英寸|英吋|"|)$/)
        if (m && +m[2] < 12) return "약 " + Math.round((+m[1]*12 + +m[2])*2.54) + "cm"
        const chineseDecades = {二十:20,三十:30,四十:40,五十:50,六十:60,七十:70,八十:80,九十:90}
        m = key.match(/^(二十|三十|四十|五十|六十|七十|八十|九十)(?:多|来|來)[岁歲]$/)
        if (m) return chineseDecades[m[1]] + "대"
        m = key.match(/^(?:in (?:their|his|her) )?(\d{2})s$/)
        if (m) return m[1] + "대"
        m = key.match(/^(?:年龄[：:]?\s*|年齡[：:]?\s*)?(\d{1,3})\s*(?:多|来|來)\s*[岁歲]$/)
        if (m && +m[1] >= 10 && +m[1] <= 110 && +m[1] % 10 === 0) return m[1] + "대"
        if (m && +m[1] < 120) return m[1] + "세 이상"
        m = key.match(/^(?:约|約|大约|大約|大概)\s*(\d{1,3})\s*[岁歲](?:左右)?$/) || key.match(/^(\d{1,3})\s*[岁歲]\s*(?:左右|上下)$/)
        if (m && +m[1] < 120) return "약 " + m[1] + "세"
        m = key.match(/^(\d{1,3})\s*[岁歲]?\s*[-–—~～至到]\s*(\d{1,3})\s*[岁歲]$/)
        if (m && +m[1] <= +m[2] && +m[2] < 120) return m[1] + "~" + m[2] + "세"
        m = key.match(/^(\d{1,3})\s*[岁歲]$/)
        if (m && +m[1] < 120) return m[1] + "세"
        m = key.match(/^(\d{2})\s*(?:岁|歲|年龄|年齡)?\s*(出头|出頭|初|中期|中段|后期|後期|末|末期)$/)
        if (m && +m[1] % 10 === 0) return m[1] + "대 " + (/^(出头|出頭|初)$/.test(m[2]) ? "초반" : /^(中期|中段)$/.test(m[2]) ? "중반" : "후반")
        m = key.match(/^(?:(early|mid|late)[ -]+)?(\d{2})s$/)
        if (m && +m[2] % 10 === 0) return m[2] + "대" + (m[1] ? " " + {early:"초반",mid:"중반",late:"후반"}[m[1]] : "")
        m = key.match(/^(\d{1,3})[ -]+(?:years? old|year-old)$/)
        if (m && +m[1] < 120) return m[1] + "세"
        return ""
    }
    function koFactLookup(value, domain, depth) {
        depth = depth || 0
        if (depth > 5) return String(value || "")
        const raw = value === undefined || value === null ? "" : String(value)
        if (!raw) return ""
        if (domain === "appearance") {
            const age = koHudAge(raw)
            if (age) return age
        }
        const direct = koExact(raw, domain)
        if (direct !== raw) return direct
        const key = raw.trim().replace(/\s+/g, " ").toLowerCase()
        const bare = key.replace(/[。！？.!?]+$/, "").trim()
        const exactBare = koExact(bare, domain)
        if (exactBare !== bare) return exactBare
        // Full-width numerals and punctuation are display variants, not new facts.
        const normalized = bare.replace(/[０-９Ａ-Ｚａ-ｚ]/g, ch => String.fromCharCode(ch.charCodeAt(0)-0xfee0))
        if (normalized !== bare) {
            const label = koFactLookup(normalized, domain, depth + 1)
            if (label !== normalized && !hasHudHan(label)) return label
        }
        const resolveKnown = (part, type) => {
            const core = part.trim()
            const label = koFactLookup(core, type || domain, depth + 1)
            return label !== core && !hasHudHan(label) ? label : ""
        }
        if (domain === "appearance") {
            const agePrefix = bare.match(/^((?:约|約|大约|大約)?\s*\d{1,3}(?:多|来|來)?[岁歲])(?:的)?(.+)$/)
            if (agePrefix) {
                const age = koHudAge(agePrefix[1]), person = resolveKnown(agePrefix[2])
                if (age && person) return person + " · " + age
            }
            const bodyPrefix = bare.match(/^(?:身材|体型|體型)(.+?)(?:的)(.+)$/)
            if (bodyPrefix) {
                const body = resolveKnown(bodyPrefix[1]), person = resolveKnown(bodyPrefix[2])
                if (body && person) return person + " · " + body
            }
            const heightPrefix = bare.match(/^身高[：:]?\s*(.+)$/)
            if (heightPrefix) { const height = koHudAge(heightPrefix[1]); if (height) return height }
        }
        if (domain === "vehicle") {
            const plate = bare.match(/^(.+?)[，,、·\s]*(?:车牌号(?:码)?|車牌號(?:碼)?|车牌|車牌)[：:]?\s*([a-z0-9][a-z0-9 -]{1,11})$/i)
            if (plate) { const v = resolveKnown(plate[1]); if (v) return v + " · 번호판 " + plate[2].toUpperCase() }
            const tail = bare.match(/^(.+?)[，,、·\s]*(车牌未知|車牌未知|车牌被遮挡|車牌被遮擋|车灯损坏|車燈損壞|后保险杠脱落|後保險槓脫落|逆向行驶|逆向行駛|超速行驶|超速行駛|正在倒车|正在倒車|发动机损坏|發動機損壞|车身有弹孔|車身有彈孔|挡风玻璃破碎|擋風玻璃破碎|车窗破碎|車窗破碎|车牌不明|車牌不明|停在路边|停在路邊|正在逃离|正在逃離)$/)
            if (tail) { const a = resolveKnown(tail[1]), b = resolveKnown(tail[2]); if (a && b) return a + " · " + b }
        }
        if (domain === "clothing") {
            const single = bare.match(/^(?:一|1)\s*[件套条條顶頂双雙副只]\s*(.+)$/)
            if (single) { const label = resolveKnown(single[1]); if (label) return label }
            const removed = bare.match(/^(?:不再穿着|不再穿著|不再戴着|不再戴著|已脱下|已脫下|已摘下)(.+)$/)
            if (removed) { const label = resolveKnown(removed[1]); if (label) return label + " 벗음" }
        }
        if (domain === "appearance") {
            // A single subject is already identified by the HUD column. Translate
            // known descriptions with a Chinese singular person classifier.
            // Never strip plural counts or unknown source descriptions.
            const singleSubject = bare.match(/^(?:一|1|１)\s*(?:名|位|个|個)\s*(.+)$/)
            if (singleSubject) {
                const core = singleSubject[1].trim()
                const translated = koFactLookup(core, "appearance", depth + 1)
                if (translated !== core && !hasHudHan(translated)) return translated
            }
        }
        if (domain === "location") {
            const directions = {东北:"북동",東北:"북동",东南:"남동",東南:"남동",西北:"북서",西南:"남서",东:"동",東:"동",西:"서",南:"남",北:"북"}
            const numberStreet = bare.match(/^(东北|東北|东南|東南|西北|西南|东|東|西|南|北)?\s*(\d+)[号號](大街|大道|街|路|公路)$/)
            if (numberStreet) return (numberStreet[1] ? directions[numberStreet[1]] + " " : "") + numberStreet[2] + "번 " + ({大街:"애비뉴",大道:"대로",街:"스트리트",路:"도로",公路:"도로"}[numberStreet[3]])
            const resolved = part => {
                const core = part.trim()
                const v = koFactLookup(core, "location", depth + 1)
                return v !== core && !hasHudHan(v) ? v : ""
            }
            const nearPrefix = bare.match(/^(?:靠近|邻近|鄰近|位于|位於|在)(.+?)(?:附近|周边|周邊)$/)
            if (nearPrefix) { const a = resolved(nearPrefix[1]); if (a) return a + " 인근" }
            const crossingSite = bare.match(/^(.+?)(?:交叉口|路口)(?:的)?(住宅|停车场|停車場|加油站|商店|建筑物|建築物)$/)
            if (crossingSite) { const a = resolved(crossingSite[1]+"交叉口"), b = resolved(crossingSite[2]); if (a && b) return a + " " + b }
            const intersection = bare.match(/^(.+?)(?:与|與|和|及)(.+?)(?:的)?(?:交叉口|交汇处|交匯處|路口)$/)
            if (intersection) {
                const a = resolved(intersection[1]), b = resolved(intersection[2])
                if (a && b) return a + " 및 " + b + " 교차로"
            }
            const streetBuilding = bare.match(/^(.+?)(?:上的|沿线的|沿線的)(.+)$/)
            if (streetBuilding) {
                const a = resolved(streetBuilding[1]), b = resolved(streetBuilding[2])
                if (a && b) return a + " " + b
            }
            const between = bare.match(/^(.+?)(?:与|與|和|及)(.+?)(?:之间|之間)(?:的(.+))?$/)
            if (between) {
                const a = resolved(between[1]), b = resolved(between[2]), c = between[3] ? resolved(between[3]) : ""
                if (a && b && (!between[3] || c)) return a + " 및 " + b + " 사이" + (c ? " " + c : "")
            }
            const relative = bare.match(/^(.+?)(附近|周边|周邊|周围|周圍|内|內|内部|內部|外|外部|外面|入口处|入口處|入口|出口处|出口處|出口|以东|以東|以西|以南|以北)$/)
            if (relative) {
                const a = resolved(relative[1])
                const suffix = {附近:"인근",周边:"주변",周邊:"주변",周围:"주변",周圍:"주변",内:"내부",內:"내부",内部:"내부",內部:"내부",外:"외부",外部:"외부",外面:"외부",入口处:"입구",入口處:"입구",入口:"입구",出口处:"출구",出口處:"출구",出口:"출구",以东:"동쪽",以東:"동쪽",以西:"서쪽",以南:"남쪽",以北:"북쪽"}
                if (a) return a + " " + suffix[relative[2]]
            }
        }
        // Translate parenthesized attributes only when both parts resolve.
        if (domain === "vehicle" || domain === "clothing") {
            const paren = bare.match(/^(.+?)\s*[（(]([^（）()]+)[）)]$/)
            if (paren) {
                const a = koFactLookup(paren[1], domain, depth + 1), b = koFactLookup(paren[2], domain, depth + 1)
                if (a !== paren[1] && b !== paren[2] && !hasHudHan(a) && !hasHudHan(b)) return a + " · " + b
            }
        }
        if (domain === "clothing") {
            const wearing = bare.match(/^(?:穿着|穿著|身穿|戴着|戴著|佩戴)\s*(.+)$/)
            if (wearing) {
                const label = koFactLookup(wearing[1], domain, depth + 1)
                if (label !== wearing[1] && !hasHudHan(label)) return label + " 착용"
            }
        }
        if (domain === "vehicle") {
            const colorPair = bare.match(/^([黑白红紅蓝藍绿綠黄黃灰紫棕橙粉银銀金])(?:色)?\s*(?:和|与|與|及|\/|／)?\s*([黑白红紅蓝藍绿綠黄黃灰紫棕橙粉银銀金])(?:色)?(?:相间|相間|双色|雙色|双拼|雙拼)?(?:的)?(.+)$/)
            if (colorPair) {
                const a = koExact(colorPair[1]+"色", "color"), b = koExact(colorPair[2]+"色", "color")
                const v = koFactLookup(colorPair[3], domain, depth + 1)
                if (!hasHudHan(a) && !hasHudHan(b) && v !== colorPair[3] && !hasHudHan(v)) return a + "·" + b + " " + v
            }
            const suspected = bare.match(/^(?:疑似|可能是)\s*(.+)$/)
            if (suspected) {
                const v = koFactLookup(suspected[1], domain, depth + 1)
                if (v !== suspected[1] && !hasHudHan(v)) return v + " 추정"
            }
            const fast = bare.match(/^(.+?)\s*(高速行驶|高速行駛)$/)
            if (fast) {
                const v = koFactLookup(fast[1], domain, depth + 1)
                if (v !== fast[1] && !hasHudHan(v)) return v + " · 고속 주행 중"
            }
        }
        if (domain === "vehicle") {
            const moving = bare.match(/^(.+?)[,，、· ]*(?:向|往)(东北|東北|东南|東南|西北|西南|东|東|西|南|北)(?:行驶|行駛|航行|飞行|飛行|移动|移動)$/)
            if (moving) {
                const vehicle = koFactLookup(moving[1], domain, depth + 1)
                const directions = {东北:"북동",東北:"북동",东南:"남동",東南:"남동",西北:"북서",西南:"남서",东:"동",東:"동",西:"서",南:"남",北:"북"}
                if (vehicle !== moving[1] && !hasHudHan(vehicle)) return vehicle + " · " + directions[moving[2]] + "쪽 이동"
            }
        }
        if (domain === "vehicle") {
            // Only compose fully resolved descriptions; preserve unknown input.
            const resolveVehiclePart = part => {
                const core = part.trim()
                const label = koFactLookup(core, "vehicle", depth + 1)
                return label !== core && !hasHudHan(label) ? label : ""
            }
            const vehicleKey = bare.replace(/[０-９]/g, ch => String(ch.charCodeAt(0) - 0xff10))
            const classifiedVehicle = vehicleKey.match(/^(\d+|[一二两兩三四五六七八九十]{1,3})\s*([辆輛艘架台部])\s*(.+)$/)
            if (classifiedVehicle) {
                const token = classifiedVehicle[1], units = {辆:"대",輛:"대",艘:"척",架:"대",台:"대",部:"대"}
                const digits = {一:1,二:2,两:2,兩:2,三:3,四:4,五:5,六:6,七:7,八:8,九:9}
                let count = /^\d+$/.test(token) ? Number(token) : digits[token]
                if (/^[二三四五六七八九]?十[一二三四五六七八九]?$/.test(token)) {
                    const parts = token.split("十")
                    count = (digits[parts[0]] || 1)*10 + (digits[parts[1]] || 0)
                }
                const label = resolveVehiclePart(classifiedVehicle[3])
                if (label && Number.isSafeInteger(count) && count > 0)
                    return label + " " + count + units[classifiedVehicle[2]]
            }
            const riding = vehicleKey.match(/^(?:正在\s*)?(驾驶着|駕駛著|驾驶|駕駛|开着|開著|乘坐|搭乘|骑着|騎著|骑乘|騎乘|乘搭)\s*(.+)$/)
            if (riding) {
                const label = resolveVehiclePart(riding[2])
                if (label) return label + (/^(驾驶|駕駛|开着|開著)/.test(riding[1]) ? " 운전 중" : " 탑승 중")
            }
            const conditions = {"受损":"손상됨","受損":"손상됨","损坏":"파손됨","損壞":"파손됨","严重损坏":"심하게 파손됨","嚴重損壞":"심하게 파손됨","撞毁":"충돌로 파손됨","撞毀":"충돌로 파손됨","冒烟":"연기가 남","冒煙":"연기가 남","起火":"화재 발생","着火":"화재 발생","著火":"화재 발생","车身有凹痕":"차체 찌그러짐","車身有凹痕":"차체 찌그러짐","无牌":"번호판 없음","無牌":"번호판 없음","没有车牌":"번호판 없음","沒有車牌":"번호판 없음","被盗":"도난당함","被盜":"도난당함","已被盗":"도난당함","已被盜":"도난당함","改装过":"개조됨","改裝過":"개조됨","有贴膜":"래핑됨","有貼膜":"래핑됨","抛锚":"고장으로 정차","拋錨":"고장으로 정차","轮胎爆裂":"타이어 파열","輪胎爆裂":"타이어 파열","车胎爆了":"타이어 파열","車胎爆了":"타이어 파열"}
            if (Object.prototype.hasOwnProperty.call(conditions, vehicleKey)) return conditions[vehicleKey]
            for (const condition of Object.keys(conditions).sort((a,b) => b.length-a.length)) {
                if (vehicleKey.length <= condition.length) continue
                if (vehicleKey.endsWith(condition)) {
                    const label = resolveVehiclePart(vehicleKey.slice(0,-condition.length).replace(/[\s,，、·:：]+$/, ""))
                    if (label) return label + " · " + conditions[condition]
                }
                if (vehicleKey.startsWith(condition)) {
                    const label = resolveVehiclePart(vehicleKey.slice(condition.length).replace(/^\s*的?\s*/, ""))
                    if (label) return label + " · " + conditions[condition]
                }
            }
            // Color-only components in a vehicle description are meaningful too.
            const colorOnly = koExact(vehicleKey, "color")
            if (colorOnly !== vehicleKey && !hasHudHan(colorOnly)) return colorOnly
        }
        if (domain === "clothing" || domain === "vehicle") {
            const colors = Object.assign({}, koReviewedTerms.color, koProjectTerms.color, koExtraTerms.color, koHudAliases.color, koDisplayTerms.color)
            if (domain === "vehicle") Object.assign(colors, {"撞毁": "충돌로 파손된", "撞毀": "충돌로 파손된", "定制改装": "맞춤 개조된", "定製改裝": "맞춤 개조된", "底盘降低": "차고를 낮춘", "底盤降低": "차고를 낮춘", "装甲": "장갑을 장착한", "裝甲": "장갑을 장착한", "受损": "손상된", "受損": "손상된", "车身有凹痕": "차체가 찌그러진", "車身有凹痕": "차체가 찌그러진", "冒烟": "연기가 나는", "冒煙": "연기가 나는", "严重损坏": "심하게 파손된", "嚴重損壞": "심하게 파손된", "wrecked": "충돌로 파손된", "custom": "맞춤 개조된", "lowered": "차고를 낮춘", "armored": "장갑을 장착한", "damaged": "손상된", "dented": "차체가 찌그러진", "smoking": "연기가 나는", "trashed": "심하게 파손된", "底盘升高": "차고를 높인", "底盤升高": "차고를 높인", "改装过": "개조된", "改裝過": "개조된", "有贴膜": "래핑된", "有貼膜": "래핑된", "破旧": "낡은", "破舊": "낡은"})
            const classified = key.match(domain === "vehicle" ? /^一[辆輛艘架台](.+)$/ : /^一[件套条條顶頂](.+)$/)
            if (classified) {
                const resolved = koFactLookup(classified[1], domain, depth + 1)
                if (resolved !== classified[1] && !hasHudHan(resolved)) return resolved
            }
            const prefixes = Object.keys(colors).sort((a,b) => b.length-a.length)
            for (const prefix of prefixes) {
                if (key.indexOf(prefix) !== 0) continue
                const tail = key.slice(prefix.length)
                if (!tail || (/^[a-z]/.test(prefix) && !/^\s/.test(tail))) continue
                const type = tail.replace(/^\s*的\s*/, "").replace(/[。！？.!?]+$/, "").trim()
                for (const table of [koDisplayTerms[domain], koExtraTerms[domain], koProjectTerms[domain], koHudAliases[domain], koReviewedTerms[domain]]) {
                    if (table && Object.prototype.hasOwnProperty.call(table, type)) return colors[prefix] + " " + table[type]
                }
                if (type) {
                    const composed = koFactLookup(type, domain, depth + 1)
                    if (composed !== type && !hasHudHan(composed)) return colors[prefix] + " " + composed
                }
            }
        }
        return hudLookup(raw)
    }
    function hasHudHan(value) {
        for (const ch of String(value || "")) {
            const cp = ch.codePointAt(0)
            if (cp === 0x3007 || (cp >= 0x3400 && cp <= 0x9fff) || (cp >= 0xf900 && cp <= 0xfaff)
                || (cp >= 0x20000 && cp <= 0x323af)) return true
        }
        return false
    }
    function koFactLabel(value, domain) {
        const raw = value === undefined || value === null ? "" : String(value)
        const direct = koFactLookup(raw, domain)
        if (direct !== raw && !hasHudHan(direct)) return direct
        const pieces = raw.split(/([,，、;；·|／\/])/)
        if (pieces.length < 3) return direct
        let changed = false
        const translated = pieces.map((piece,index) => {
            if (index % 2) return piece
            const core = piece.trim()
            if (!core) return piece
            const label = koFactLookup(core, domain)
            if (label === core) return piece
            changed = true
            return piece.replace(core, label)
        })
        // Preserve a completely unknown source string verbatim; do not mask it.
        // Split English-only compounds too, and keep every unresolved component.
        if (!changed) return direct
        return translated.map((piece,index) => index % 2 && /[，、；／]/.test(piece) ? " · " : piece).join("")
    }
    function koSuspectCount(value) {
        const key = String(value || "").trim().replace(/[。！？.!?]+$/, "").trim()
            .replace(/[０-９]/g, ch => String(ch.charCodeAt(0) - 0xff10))
        const token = "([0-9]+|[零〇一二两兩三四五六七八九十百]+)"
        const noun = "(?:犯罪嫌疑人|嫌疑人|嫌疑犯|嫌犯|疑犯)"
        const classifier = "(?:名|个|個|位|人)"
        const prefix = new RegExp("^" + token + "\\s*" + classifier + "?\\s*" + noun + "$")
        const suffix = new RegExp("^" + noun + "\\s*[：:]?\\s*" + token + "\\s*" + classifier + "?$")
        const m = key.match(prefix) || key.match(suffix) || key.match(/^(\d+)\s+suspects?$/i)
        if (!m) return ""
        const digits = {零:0,〇:0,一:1,二:2,两:2,兩:2,三:3,四:4,五:5,六:6,七:7,八:8,九:9}
        let n = 0, part = 0
        if (/^\d+$/.test(m[1])) n = Number(m[1])
        else {
            for (const ch of m[1]) {
                if (ch === "十" || ch === "百") { n += (part || 1) * (ch === "十" ? 10 : 100); part = 0 }
                else part = digits[ch]
            }
            n += part
        }
        return Number.isSafeInteger(n) && n >= 0 ? "용의자 " + n + "명" : ""
    }
    function hudLabel(value) {
        return koFactLabel(value, "status")
    }
    function hudLookup(value) {
        const raw = String(value || "")
        const count = koSuspectCount(raw)
        if (count) return count
        const labels = {
            "空中单位": "공중 지원", "战术单位": "전술 병력", "特警": "SWAT", "SWAT": "SWAT", "swat": "SWAT",
            "国安局": "국가안보국", "路障": "도로 차단", "支援": "지원 병력",
            "空中支援": "공중 지원", "身份已确认": "신원 확인",
            "嫌犯分头行动": "용의자 분산 이동", "多名嫌犯": "다수 용의자",
            "继续搜索": "수색 계속", "已下达搜索指令": "수색 지시",
            "已下达撤回指令": "철수 지시", "追踪信号已丢失": "추적 신호 끊김",
            "追踪信号已恢复": "추적 신호 복구", "追踪信号正常": "추적 신호 정상",
            "报告目视": "용의자 발견", "恢复目视": "용의자 재발견",
            "失去目视": "용의자 놓침", "接到报案": "신고 접수", "疑似发现": "용의자 추정 발견",
            "未知车辆": "차량 미확인", "徒步": "도보", "已知外貌": "인상착의 확인",
            "上装": "상의", "下装": "하의", "全身": "전신", "头部": "머리"
        }
        if (Object.prototype.hasOwnProperty.call(labels, raw)) return labels[raw]
        const key = raw.trim().replace(/\s+/g, " ").toLowerCase(), extra = koExtraTerms.status
        if (Object.prototype.hasOwnProperty.call(labels, key)) return labels[key]
        if (Object.prototype.hasOwnProperty.call(extra, key)) return extra[key]
        // The native visual-only recognizer also accepts a combined sight-loss
        // and search report. Preserve both facts in its Korean display label.
        const compact = key.replace(/[\s，。！？、；：,.!?;:’']/g, "")
        if (compact === "失去目视继续搜索" || compact === "失去目視繼續搜索" || compact === "失去目視繼續搜尋" || compact === "lostvisualcontinuingthesearch")
            return "용의자 놓침, 수색 계속"
        // For known complete status labels only, tolerate final punctuation.
        // Unrecognized text must keep its original characters and spacing.
        const bare = key.replace(/[。！？.!?]+$/, "").trim()
        if (Object.prototype.hasOwnProperty.call(labels, bare)) return labels[bare]
        if (Object.prototype.hasOwnProperty.call(extra, bare)) return extra[bare]
        const alias = koExact(bare, "status")
        if (alias !== bare) return alias
        return raw
    }
    function stageLabel(item) {
        const rawUnit = item.unit || "支援"
        const unit = hudLabel(rawUnit)
        const phase = supportPhase(item.stage,rawUnit,item.direction)
        if (item.stage === "refueling") return unit + " 급유 중"
        if (item.stage === "returning") return unit + " 복귀 중"
        if (phase !== "outbound_order") {
            if (isRoadblockUnit(rawUnit)) {
                if (item.stage === "deploying") return "도로 차단 설치 중"
                if (item.stage === "requested") return "도로 차단 요청"
                if (item.stage === "ordered") return "도로 차단 지시"
                if (item.stage === "authorized") return "도로 차단 승인"
            } else {
                if (item.stage === "requested") return unit + " 요청"
                if (item.stage === "ordered") return unit + " 출동 지시"
                if (item.stage === "authorized") return unit + " 출동 승인"
                if (item.stage === "dispatched") return unit + " 출동"
                if (item.stage === "expected") return unit + " 도착 예정"
                if (item.stage === "deploying") return unit + " 배치 중"
                if (item.stage === "arriving") return unit + " 현장 접근 중"
            }
        }
        // Roadblocks are set rather than arriving as a responding unit.
        if (isRoadblockUnit(rawUnit)) {
            if (phase === "pending") return "도로 차단 대기"
            if (phase === "on_scene") return "도로 차단 완료"
        }
        switch (phase) {
        case "outbound_order": return unit + " "
            + (item.action === "stand_down" ? "철수" : "복귀") + " "
            + (item.stage === "authorized" ? "승인" : item.stage === "requested" ? "요청" : "지시")
        case "pending": return unit + " 대기"
        case "incoming": return unit + " 이동 중"
        case "on_scene": return unit + " 현장 도착"
        case "leaving": return unit + " 철수 중"
        case "withdrawn": return unit + " 철수 완료"
        case "unavailable": return unit + " 지원 불가"
        case "deploying": return unit + " 배치 중"
        case "reported": return ""
        default: return hudLabel(item.label || rawUnit)
        }
    }
    readonly property var availableDeploymentItems: {
        if (!status || !status.deployments) return []
        const ranks = {on_scene:0, incoming:1, deploying:1, pending:2,
                       reported:3, unavailable:4, outbound_order:5, leaving:5, withdrawn:6}
        return status.deployments.filter(function(item) {
            if (!item || !item.stage || item.stage === "reported" || !inputFact(item)) return false
            const until = Math.max(Number(item.updatedAt) + root.deploymentDurationSec,
                                  Number(root.deploymentHoldUntil[item.unit + ":" + item.updatedAt] || 0))
            if (root.currentTimeSec > until) return false
            return true
        }).slice().sort(function(a, b) {
            return (ranks[root.supportPhase(a.stage,a.unit,a.direction)] ?? 99)
                 - (ranks[root.supportPhase(b.stage,b.unit,b.direction)] ?? 99)
        })
    }
    readonly property var availableSupportItems: availableDeploymentItems.concat(
        (status && status.deploymentPlans || []).filter(item => item && inputFact(item)
            && ageSec(item.updatedAt) <= root.deploymentDurationSec && item.stage !== "reported")
            .map(item => Object.assign({},item,{noticeOnly:true})))
    property bool supportNoticeEnabled: false
    property var settledDeployments: []
    property var retainedDeploymentItems: []
    property var supportQueue: []
    property var supportNotice: null
    property var supportSeen: ({})
    property bool supportTransitionActive: false
    property real supportTransitionProgress: 0
    readonly property var deploymentItems: {
        const items = statusPresence.exiting ? retainedDeploymentItems
            : settledDeployments.filter(item => availableDeploymentItems.some(current => current.unit === item.unit))
        const order = {"空中单位":0,"战术单位":1,"特警":1,"国安局":1,"路障":3}
        return items.slice().sort((a,b) => (order[a.unit] ?? 2)-(order[b.unit] ?? 2))
    }
    function supportKey(item) { return item.unit + (item.noticeOnly ? ":plan" : "") }
    function supportSignature(item) { return supportKey(item)+":"+supportPhase(item.stage,item.unit,item.direction) }
    function settleSupport(item) {
        if (item.noticeOnly) return
        const old = settledDeployments.find(value => value.unit === item.unit)
        if (JSON.stringify(old) === JSON.stringify(item)) return
        settledDeployments = settledDeployments.filter(old => old.unit !== item.unit).concat([item])
    }
    function synchronizeSupport() {
        if (!presentationReady) return
        if (!showStatus || !status) {
            supportHold.stop(); supportTransition.stop(); supportTransitionActive = false
            supportNotice = null; supportQueue = []; supportSeen = ({}); settledDeployments = []
            refreshStatusPresentation(); return
        }
        const items = availableSupportItems, seen = Object.assign({},supportSeen)
        settledDeployments = settledDeployments.filter(old => availableDeploymentItems.some(item => item.unit === old.unit))
        supportQueue = supportQueue.filter(old => items.some(item => supportKey(item) === supportKey(old)))
        for (const item of items) {
            const signature = supportSignature(item), key = supportKey(item)
            if (seen[key] === signature) {
                if (supportNotice && supportSignature(supportNotice) === signature) supportNotice = item
                else if (supportQueue.some(old => supportKey(old) === key))
                    supportQueue = supportQueue.map(old => supportKey(old) === key ? item : old)
                else settleSupport(item)
                continue
            }
            seen[key] = signature
            // v1.1: no separate 2s notice. A new stage updates its support row directly.
            if (!root.supportNoticeEnabled || ageSec(item.updatedAt) >= 2) {
                // Resuming an older snapshot must not replay a fresh notice.
                supportQueue = supportQueue.filter(old => supportKey(old) !== key)
                if (supportNotice && supportKey(supportNotice) === key) {
                    supportHold.stop(); supportTransition.stop(); supportTransitionActive = false
                    supportNotice = null; majorPresence.dismiss()
                }
                settleSupport(item)
            }
            else if (supportNotice && supportKey(supportNotice) === key && !supportTransitionActive) {
                supportNotice = item; supportHold.restart()
            } else supportQueue = supportQueue.filter(old => supportKey(old) !== key).concat([item])
        }
        for (const key of Object.keys(seen)) if (!items.some(item => supportKey(item) === key)) delete seen[key]
        supportSeen = seen
        if (supportNotice && !items.some(item => supportKey(item) === supportKey(supportNotice))) {
            supportHold.stop(); supportTransition.stop(); supportTransitionActive = false; supportNotice = null
        }
        beginSupportNotice()
        refreshStatusPresentation()
    }
    function beginSupportNotice() {
        if (supportNotice || !supportQueue.length) return
        supportNotice = supportQueue[0]; supportQueue = supportQueue.slice(1)
        refreshStatusPresentation(); supportHold.restart()
    }
    function transferSupport() {
        if (!supportNotice) return
        supportTransitionProgress = 0
        supportTransitionActive = !reducedMotion
        settleSupport(supportNotice)
        if (supportTransitionActive) supportTransition.restart()
        else finishSupportTransfer()
    }
    function finishSupportTransfer() {
        majorPresence.dismiss()
        supportTransitionActive = false; supportNotice = null
        refreshStatusPresentation(); beginSupportNotice()
    }
    Timer { id: supportHold; interval: 2000; onTriggered: root.transferSupport() }
    NumberAnimation {
        id: supportTransition; target: root; property: "supportTransitionProgress"; from: 0; to: 1
        duration: root.sideExitMs; easing.type: Easing.Linear; onFinished: root.finishSupportTransfer()
    }
    onAvailableDeploymentItemsChanged: Qt.callLater(synchronizeSupport)
    onAvailableSupportItemsChanged: Qt.callLater(synchronizeSupport)
    onShowStatusChanged: Qt.callLater(synchronizeSupport)

    ListModel { id: peopleModel; dynamicRoles: true }
    function personIndex(key) {
        for (let i=0; i<peopleModel.count; ++i)
            if (peopleModel.get(i).fact.columnKey === key) return i
        return -1
    }
    function syncPeopleModel() {
        const wanted = appearanceColumns.map(p => p.columnKey)
        for (let i=peopleModel.count-1; i>=0; --i) {
            const row=peopleModel.get(i)
            if (wanted.indexOf(row.fact.columnKey) < 0) {
                if (reducedMotion) peopleModel.remove(i)
                else peopleModel.setProperty(i,"retiring",true)
            }
        }
        appearanceColumns.forEach(function(person, slot) {
            const i=personIndex(person.columnKey), signature=JSON.stringify(person)
            if (i < 0) {
                // A replacement must not briefly expose a third column while
                // an old unattributed report is still fading out.
                if (peopleModel.count >= 2)
                    for (let j=peopleModel.count-1;j>=0;--j)
                        if (peopleModel.get(j).retiring) { peopleModel.remove(j); break }
                peopleModel.append({fact:person,signature:signature,retiring:false,activeSlot:slot})
            }
            else {
                if (peopleModel.get(i).signature !== signature) {
                    peopleModel.setProperty(i,"fact",person)
                    peopleModel.setProperty(i,"signature",signature)
                }
                peopleModel.setProperty(i,"activeSlot",slot)
                peopleModel.setProperty(i,"retiring",false)
                if (i !== slot) peopleModel.move(i,slot,1)
            }
        })
    }
    function finishPersonExit(key) {
        const i=personIndex(key)
        if (i>=0 && peopleModel.get(i).retiring) peopleModel.remove(i)
    }
    onAppearanceColumnsChanged: syncPeopleModel()

    // Keep delegates keyed by unit. A new phase updates the same chip; removed
    // units remain only for their 90ms fade, without changing reported facts.
    ListModel { id: deploymentModel; dynamicRoles: true }
    function deploymentIndex(unit) {
        for (let i = 0; i < deploymentModel.count; i++)
            if (deploymentModel.get(i).fact.unit === unit) return i
        return -1
    }
    function syncDeploymentModel() {
        if (!deploymentModel) return
        const wanted = deploymentItems.map(item => item.unit)
        for (let i = deploymentModel.count-1; i >= 0; i--) {
            const row = deploymentModel.get(i)
            if (wanted.indexOf(row.fact.unit) < 0) {
                if (reducedMotion) deploymentModel.remove(i)
                else if (!row.retiring) {
                    holdGeometry()
                    deploymentModel.setProperty(i, "retiring", true)
                }
            }
        }
        deploymentItems.forEach(function(item, position) {
            let index = deploymentIndex(item.unit)
            const signature = JSON.stringify(item)
            if (index < 0) {
                deploymentModel.insert(position, {fact: item, signature: signature, retiring: false, activeSlot: position})
            } else {
                if (deploymentModel.get(index).signature !== signature) {
                    deploymentModel.setProperty(index, "fact", item)
                    deploymentModel.setProperty(index, "signature", signature)
                }
                deploymentModel.setProperty(index, "retiring", false)
                deploymentModel.setProperty(index,"activeSlot",position)
                if (index !== position) deploymentModel.move(index,position,1)
            }
        })
    }
    function finishDeploymentExit(unit) {
        const index = deploymentIndex(unit)
        if (index >= 0 && deploymentModel.get(index).retiring) deploymentModel.remove(index)
    }
    onDeploymentItemsChanged: syncDeploymentModel()
    onReducedMotionChanged: {
        syncDeploymentModel()
        syncPeopleModel()
        if (reducedMotion) {
            wantedPulse = 1
            if (supportTransitionActive) { supportTransition.stop(); finishSupportTransfer() }
        }
    }
    Component.onCompleted: { console.info("[SongGrylls Korean HUD review] loaded"); presentationReady = true; refreshStatusPresentation(); synchronizeSupport(); syncDeploymentModel(); syncPeopleModel() }
    // Label (D): left 4 + icon 16 + gap 4 + text + right 6 (+1 rounding slack), stroke drawn inside.
    // Each support chip hugs its own label (icon 16 + gap 4 + label + 2*5 inset + 1 stroke slack).
    function deploymentChipWidth(item) { return item ? Math.ceil(depMetrics.advanceWidth(stageLabel(item)))+31 : 0 }
    // Left-packed flow: up to two chips per row, wrapping when the pair does not fit.
    function supportSlots(rowWidth) {
        const out = []; let x = 0, y = 0, inRow = 0
        for (const item of deploymentItems) {
            const w = Math.min(rowWidth, deploymentChipWidth(item))
            if (inRow > 0 && (inRow >= 2 || x + 8 + w > rowWidth)) { x = 0; y += supportChipHeight + 8; inRow = 0 }
            const left = inRow ? x + 8 : 0
            out.push({x: left, y: y, w: w})
            x = left + w; inRow += 1
        }
        return out
    }
    readonly property real deploymentChipNaturalWidth: Math.ceil(Math.max(0,
        ...deploymentItems.map(item => Math.ceil(depMetrics.advanceWidth(stageLabel(item)))))+31)
    readonly property bool showDeploymentChip: deploymentItems.length > 0
    readonly property bool supportArrived: deploymentItems.some(item => item.stage === "on_scene")
    // A general identity report may refer to someone else. Keep its own age in
    // a quiet header badge; never drop it merely because one named row exists.
    readonly property bool identityInAppearanceHeader: appearanceItems.length > 0
        && (suspectsObj !== null && suspectsObj.state === "identified"
            || appearanceItems.some(person => person.identityConfirmed === true))
    readonly property bool showSuspectsChip: suspectsObj !== null && !identityInAppearanceHeader
    readonly property bool threatConfirmed: threatObj !== null && threatObj.certainty === "confirmed"
    function inputMajorEvent() {
        return null // This presentation slot now belongs exclusively to support.
    }
    readonly property var majorEventObj: inputMajorEvent()
    onMajorEventObjChanged: { if (!majorEventObj) holdGeometry(); refreshStatusPresentation() }
    readonly property bool hasAnyStatus: inputStatusVisible(status)

    // --- Derived caption fields (never mutate status!) ---------------------
    property string timedCaptionKey: ""
    property real timedCaptionAt: -1
    function syncCaptionClock() {
        const key = caption ? String(caption.identity || caption.audioId || caption.text || "") : ""
        if (key !== timedCaptionKey) { timedCaptionKey = key; timedCaptionAt = -1 }
        if (!caption) return
        if (caption.updatedAt !== undefined && isFinite(Number(caption.updatedAt)))
            timedCaptionAt = Number(caption.updatedAt)
        else {
            const report = status && status.lastReport
            if (report && caption.audioId && report.asset_id === caption.audioId && isFinite(Number(report.updatedAt)))
                timedCaptionAt = Number(report.updatedAt)
        }
    }
    // Only complete, unambiguous visual-only messages may be collapsed into
    // the status headline. Tactical speech is always retained verbatim.
    function visualOnlyMessage(text) {
        const key = String(text).toLowerCase().replace(/[\s，。！？、；：,.!?;:’']/g, "")
        if (["失去目视","失去目视继续搜索","lostvisual","lostvisualcontinuingthesearch","용의자놓침","용의자놓침수색계속"].indexOf(key) >= 0) return "lost"
        if (["报告目视","恢复目视","已恢复目视","visualconfirmed","visualregained","용의자발견","용의자재발견"].indexOf(key) >= 0) return "visual"
        return ""
    }
    readonly property string captionVisualOnly: visualOnlyMessage(captionDisplayPlain)
    readonly property bool captionRedundant: hasAnyStatus && !captionProvisional && visualObj !== null
        && !visualStale && captionVisualOnly !== ""
        && (captionVisualOnly === "lost" ? visualState === "lost"
            && (!/搜索|search|수색/i.test(captionDisplayPlain) || mergeSearch) : isVisualConfirmed)
    readonly property bool captionSuperseded: hasAnyStatus && !captionProvisional && visualObj !== null
        && captionVisualOnly !== "" && timedCaptionAt >= 0
        && timedCaptionAt < Number(visualObj.updatedAt)
        && (captionVisualOnly === "lost" ? isVisualConfirmed : visualState === "lost")
    function captionPlain(value) {
        if (!value) return ""
        const stable = String(value.stableText || ""), draft = String(value.provisionalText || "")
        return stable.length || draft.length ? stable+draft : String(value.text || "")
    }
    function captionKey(value) {
        return value ? JSON.stringify([String(value.identity || value.audioId || captionPlain(value)),
            String(value.audioId || "")]) : ""
    }
    function captionRole(value) {
        const role = value ? String(value.speakerRole || "").trim().toLowerCase() : ""
        if (["dispatcher","dispatch","central_dispatch","中央调度"].indexOf(role) >= 0) return "dispatcher"
        if (["officer","警员"].indexOf(role) >= 0) return "officer"
        return role === "air_dispatch" ? role : ""
    }
    function captionTime(value) {
        if (!value) return -1
        if (value.updatedAt !== undefined && isFinite(Number(value.updatedAt))) return Number(value.updatedAt)
        const report = status && status.lastReport
        if (report && value.audioId && report.asset_id === value.audioId && isFinite(Number(report.updatedAt))) return Number(report.updatedAt)
        return -1
    }
    function captionIsVisible(value) {
        if (!showCaption || !hasVideoArea || !value || value.visible === false || !captionPlain(value).trim()) return false
        const plain = captionPlain(value), visual = visualOnlyMessage(plain)
        if (hasAnyStatus && value.provisional !== true && visualObj !== null && visual !== "") {
            if (!visualStale && (visual === "lost" ? visualState === "lost"
                && (!/搜索|search|수색/i.test(plain) || mergeSearch) : isVisualConfirmed)) return false
            const at = captionTime(value)
            if (at >= 0 && at < Number(visualObj.updatedAt)
                && (visual === "lost" ? isVisualConfirmed : visualState === "lost")) return false
        }
        return true
    }
    readonly property bool captionVisible: visibleCaptionInputs.length > 0
    readonly property bool captionProvisional: caption ? caption.provisional === true : false
    readonly property string captionStable: caption && caption.stableText ? String(caption.stableText) : ""
    readonly property string captionDraft:  caption && caption.provisionalText ? String(caption.provisionalText) : ""
    readonly property string captionFallback: caption && caption.text ? String(caption.text) : ""
    readonly property string captionDisplayPlain: (captionStable.length > 0 || captionDraft.length > 0)
                                                  ? (captionStable + captionDraft) : captionFallback
    readonly property string captionSourceText: (caption && caption.sourceText) ? String(caption.sourceText) : ""
    readonly property string captionSpeakerRole: captionRole(caption)
    readonly property string captionSpeakerLabel: captionSpeakerRole === "dispatcher" ? "상황실"
        : captionSpeakerRole === "officer" ? "경찰관" : captionSpeakerRole === "air_dispatch" ? "공중 지원" : "경찰 무전"
    readonly property bool captionShowEnglish: (showSourceText || caption && caption.showEnglish === true) && captionSourceText.length > 0
    readonly property string captionIdentity: caption ? String(caption.identity || "") + "|" + captionDisplayPlain : ""

    // Formatted rich text: pinned confirmed prefix in crisp ink, trailing draft in calmer ink
    readonly property string captionRichHtml: {
        if (captionProvisional && (captionStable.length > 0 || captionDraft.length > 0)) {
            const p = escapeHtml(captionStable)
            const d = escapeHtml(captionDraft)
            return "<font color=\"" + cInkPrimary + "\">" + p + "</font>"
                 + "<font color=\"" + cInkProvisional + "\">" + d + "</font>"
        }
        if (captionProvisional) {
            return "<font color=\"" + cInkProvisional + "\">" + escapeHtml(captionDisplayPlain) + "</font>"
        }
        return "<font color=\"" + cInkPrimary + "\">" + escapeHtml(captionDisplayPlain) + "</font>"
    }

    // Calm resting opacity when radio is silent (keeps status legible without hogging view)
    readonly property real statusRestingOpacity: captionVisible || supportNotice !== null

                                                 ? 1.0 : 0.88

    // When GameSub is configured at "top" AND actively displaying, relocate the
    // police caption strip just above GTA's native subtitle band (76% H) so it
    // never collides with top-centered GameSub text.
    readonly property bool relocateCaptionAboveNative: !bottomRight && gameSubActive && gameSubPosition === "top"
    readonly property bool captionOutsideStack: relocateCaptionAboveNative
    readonly property rect statusBounds: statusPresence.shown
        ? Qt.rect(videoRect.x + (policeStack.x+statusWrapper.x+statusCard.x)*hudScale,
                  videoRect.y + (policeStack.y+statusWrapper.y+statusCard.y)*hudScale,
                  statusCard.width*hudScale, statusCard.height*hudScale)
        : Qt.rect(0, 0, 0, 0)

    // =======================================================================
    // Video Content Stage (strictly bounded to actual displayed video frame)
    // =======================================================================
    Item {
        id: videoFrame
        x: root.videoRect.x
        y: root.videoRect.y
        width: root.vW
        height: root.vH
        clip: true

        Item {
            id: videoStage
            width: root.designWidth
            height: root.designHeight
            scale: root.hudScale
            transformOrigin: Item.TopLeft
            readonly property real marginX: root.hudLeftMargin
            readonly property real marginY: root.hudTopMargin + (root.hudScale > 0 ? root.topInset/root.hudScale : 0)
            readonly property real captionMaxWidth: root.captionWidthLimit
            readonly property real bottomEdge: Math.min(height-root.hudBottomMargin, root.hudScale > 0
                ? (root.height-root.videoRect.y-root.bottomInset)/root.hudScale-marginX : height-root.hudBottomMargin)

            // -------------------------------------------------------------------
            // Corner stack: top-left grows down; bottom-right grows up.
            // -------------------------------------------------------------------
            Item {
                id: policeStack
                x: root.bottomRight ? videoStage.width-videoStage.marginX-width : videoStage.marginX
                y: root.bottomRight ? videoStage.bottomEdge-height : videoStage.marginY
                width: Math.max(statusWrapper.width,majorEventWrapper.width,topCaptionHost.width)
                height: statusSlot.height+majorEventWrapper.height+topCaptionHost.height

                // ===============================================================
                // 1. STATUS INDICATOR CAPSULE (Confirmed Facts Only)
                // ===============================================================
                Item {
                    id: statusSlot
                    x: root.bottomRight ? policeStack.width-width : 0
                    y: root.bottomRight ? topCaptionHost.height+majorEventWrapper.height : 0
                    width: statusWrapper.width
                    height: statusSlotH.value
                    DampedScalar {
                        id: statusSlotH
                        target: statusPresence.shown ? statusWrapper.height : 0
                        deferred: false
                        settleHidden: statusPresence.shown && statusPresence.progress > 0
                            || ((!captionBoxTop.shown || root.captionOutsideStack || captionBoxTop.entering)
                                && (!majorPresence.shown || majorPresence.entering))
                    }
                }
                Item {
                    id: statusWrapper
                    objectName: "policeStatusCard"
                    x: statusSlot.x
                    y: statusSlot.y + (root.bottomRight ? statusSlot.height-height : 0)
                    width: Math.min(root.nativeMinimapWidth,cardW.value)
                    height: cardH.value
                    visible: statusPresence.shown
                    property bool entryLayoutReady: true
                    opacity: entryLayoutReady ? 1 : 0
                    // The native window can have been hidden. Let its first
                    // layout polish finish before measuring the seed's centre.
                    Timer {
                        id: statusEntryMeasure
                        interval: root.reducedMotion ? 0 : 32
                        onTriggered: {
                            root.arrangeStatusContent()
                            cardW.snap(); cardH.snap()
                            statusWrapper.entryLayoutReady = true
                        }
                    }
                    SidePresence {
                        id: statusPresence
                        revealReady: statusWrapper.entryLayoutReady && statusSlot.height+0.5 >= statusWrapper.height
                        onPreparingEntry: {
                            statusWrapper.entryLayoutReady = false
                            cardW.snap(); cardH.snap()
                            statusEntryMeasure.restart()
                        }
                        onRetired: {
                            if (!root.status) {
                                root.displayedStatusSignature = ""
                                root.displayedStatus = null
                                root.factRevisions = ({}); root.textColors = ({})
                            } else if (root.showStatus && !root.inputStatusVisible(root.status)) {
                                root.displayedStatusSignature = ""
                                root.displayedStatus = null
                            }
                        }
                    }

                    Rectangle {
                        id: statusCard
                        objectName: "policeStatusPanel"
                        // Veyra native D3D12 video-cutout integration (passive = never eats clicks)
                        readonly property bool videoCover: statusWrapper.visible && statusWrapper.opacity > 0.01
                        readonly property bool passiveVideoCover: true
                        readonly property real coverRadius: radius

                        readonly property int leftPadding: root.statusHorizontalPadding
                        readonly property int rightPadding: root.statusHorizontalPadding
                        readonly property real targetWidth: root.desiredStatusWidth
                        readonly property real targetHeight: root.hasAnyStatus || statusPresence.shown
                            ? Math.min(root.statusHeightLimit, Math.ceil(statusContent.implicitHeight+18)) : 0
                        readonly property real shownWidth: cardW.value
                        readonly property bool widthAnimating: cardW.animating
                        x: root.bottomRight ? statusWrapper.width-width : 0
                        y: (statusWrapper.height-height)/2
                        width: root.revealWidth(statusWrapper.width,statusPresence.progress)
                        height: root.revealHeight(statusWrapper.height,statusPresence.progress)
                        DampedScalar { id: cardW; objectName: "policeCardWidthMotion"; target: statusCard.targetWidth; deferred: root.geometryHolding && target < value; settleHidden: !statusPresence.shown || statusPresence.progress === 0 }
                        DampedScalar { id: cardH; objectName: "policeCardHeightMotion"; target: statusCard.targetHeight; deferred: root.geometryHolding && target < value; settleHidden: !statusPresence.shown || statusPresence.progress === 0 }
                        radius: root.statusCornerRadius
                        color: root.cPlateBg
                        border.width: 0
                        clip: true

                        Column {
                            id: statusContent
                            objectName: "policeStatusContent"
                            opacity: root.statusRestingOpacity
                            x: statusCard.leftPadding
                            y: 9
                            readonly property real targetInnerWidth: Math.max(0,statusCard.targetWidth-statusCard.leftPadding-statusCard.rightPadding)
                            width: targetInnerWidth
                            spacing: 0
                            Behavior on opacity { NumberAnimation { duration: root.dur(root.animEnterMs) } }

                            Column {
                                id: statusBody
                                objectName: "policeStatusBody"
                                width: parent.width
                                spacing: 6

                                // --- ROW A: Primary Visual Status (First-Glance #1) ---
                                RowLayout {
                                    id: headerRow
                                    readonly property real edgeWidth: Math.max(statusBadge.width,visualAge.visible ? visualAge.contentWidth : 0)
                                    width: parent.width
                                    spacing: 7
                                    visible: root.visualObj !== null || root.searchObj !== null || root.wantedStyleObj !== null
                                    opacity: visualMotion.level
                                    transform: Translate { y: visualMotion.lift }
                                    FactMotion {
                                        id: visualMotion
                                        factKey: "visual"
                                        available: headerRow.visible
                                        revision: JSON.stringify([root.headerLabel, root.primaryStatusUpdatedAt,
                                            root.mergeSearch && root.searchObj && root.searchObj.updatedAt])
                                    }

                                    Item {
                                        Layout.preferredWidth: headerRow.edgeWidth
                                        Layout.minimumWidth: headerRow.edgeWidth
                                        Layout.maximumWidth: headerRow.edgeWidth
                                        Layout.preferredHeight: 18
                                        // v1.1 status badge: solid tag, dark 11 Bold text.
                                        Rectangle {
                                            id: statusBadge
                                            objectName: "policeStatusBadge"
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: Math.ceil(statusBadgeLabel.implicitWidth) + 12
                                            height: 18
                                            color: root.statusBadgeColor()
                                            HudText {
                                                id: statusBadgeLabel
                                                objectName: "policeStatusBadgeLabel"
                                                anchors.centerIn: parent
                                                text: root.statusBadgeText()
                                                color: "#0D0F14"
                                                font.pixelSize: root.pxAge
                                                font.weight: Font.Bold
                                                textFormat: Text.PlainText
                                            }
                                        }
                                    }

                                    DispatchTicker {
                                        objectName: "policeVisualHeadline"
                                        textObjectName: "policeVisualHeadlineLine"
                                        Accessible.name: text
                                        Layout.alignment: Qt.AlignVCenter
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: root.headerTitle
                                        color: root.isStandDown ? root.cText2 : root.cInkPrimary
                                        font.family: root.uiFont
                                        font.pixelSize: root.pxHeadline
                                        font.weight: Font.Bold
                                        pixelsPerSecond: 28
                                    }

                                    // Independent visual-state age tag
                                    HudText {
                                        id: visualAge
                                        objectName: "policeVisualAge"
                                        transform: LayoutShift { item: visualAge }
                                        Layout.alignment: Qt.AlignVCenter
                                        visible: root.primaryStatusUpdatedAt >= 0
                                        text: root.formatAge(root.primaryStatusUpdatedAt, false)
                                        color: root.cInkPrimary
                                        opacity: root.ageOpacity
                                        font.pixelSize: root.pxAge
                                        Layout.preferredWidth: headerRow.edgeWidth
                                        Layout.minimumWidth: headerRow.edgeWidth
                                        Layout.maximumWidth: headerRow.edgeWidth
                                        horizontalAlignment: Text.AlignRight
                                    }
                                }

                                RowLayout {
                                    objectName: "policeSearchDetail"
                                    width: parent.width
                                    visible: root.searchObj !== null && root.visualObj !== null && !root.mergeSearch
                                    spacing: 7
                                    opacity: searchMotion.level
                                    transform: Translate { y: searchMotion.lift }
                                    FactMotion {
                                        id: searchMotion
                                        factKey: "search"
                                        available: root.searchObj !== null
                                        revision: JSON.stringify([root.searchLabel, root.searchObj && root.searchObj.updatedAt])
                                    }
                                    HudText {
                                        Layout.fillWidth: true
                                        text: root.mergeSearch ? "수색 상황" : root.searchLabel
                                            horizontalAlignment: Text.AlignHCenter
                                        color: root.searchObj ? root.factValueInk(root.searchObj.updatedAt, false) : root.cInkSecondary
                                        font.pixelSize: root.pxMeta
                                    }
                                    HudText {
                                        objectName: "policeSearchAge"
                                        visible: false
                                        text: root.searchObj ? root.formatAge(root.searchObj.updatedAt, false) : ""
                                        color: root.searchObj ? root.ageInk(root.searchObj.updatedAt) : root.cInkMuted
                                        font.pixelSize: root.pxMeta
                                        Layout.preferredWidth: root.ageColumnWidth
                                        Layout.minimumWidth: root.ageColumnWidth
                                        Layout.maximumWidth: root.ageColumnWidth
                                        horizontalAlignment: Text.AlignRight
                                    }
                                }

                                // Subtle divider between status/sensor layer and last-known facts
                                Rectangle {
                                    objectName: "policeStatusDivider"
                                    width: parent.width
                                    height: 1
                                    color: root.cDivider
                                    visible: root.visualObj !== null && !root.isStandDown
                                        && (root.mobilityObj !== null || root.locationObj !== null
                                            || root.appearanceColumns.length > 0 || root.threatObj !== null
                                            || root.showSuspectsChip || root.showDeploymentChip)
                                }

                                // --- ROW C: Last Confirmed Intel (Vehicle/Mode + Location/Source) ---
                                // Each fact tracks & displays its OWN independent age.
                                // All reported location roles share the "最后位置" title.
                                // and dims naturally by age so stale facts never look freshly updated.
                                Column {
                                    id: factsCol
                                    transform: LayoutShift { item: factsCol }
                                    width: parent.width
                                    spacing: 6
                                    visible: !root.isStandDown

                                MotionBlock {
                                    id: mobilityBlock
                                    width: parent.width
                                    source: root.mobilityObj && !root.isStandDown ? root.mobilityObj : null
                                    // Structured Vehicle/Mode row
                                    RowLayout {
                                        id: mobilityRow
                                        width: parent.width
                                        spacing: root.clueGap
                                        opacity: mobilityMotion.level
                                        transform: Translate { y: mobilityMotion.lift }
                                        FactMotion {
                                            id: mobilityMotion
                                            factKey: "mobility"
                                            available: mobilityBlock.presented !== null
                                            revision: JSON.stringify([root.mobilityText(mobilityBlock.presented), mobilityBlock.presented && mobilityBlock.presented.colorKey,
                                                mobilityBlock.presented && mobilityBlock.presented.updatedAt])
                                        }
                                        ClueIcon {
                                            objectName: "policeMobilityGlyph"
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.preferredWidth: root.clueIconSize
                                            Layout.preferredHeight: root.clueIconSize
                                            name: !mobilityBlock.presented ? "clue-vehicle"
                                                : mobilityBlock.presented.mode === "foot" ? "clue-foot"
                                                : mobilityBlock.presented.mode === "boat" ? "clue-boat" : "clue-vehicle"
                                        }
                                        HudText {
                                            objectName: "policeMobilityLabel"
                                            Layout.alignment: Qt.AlignVCenter
                                            text: (mobilityBlock.presented && mobilityBlock.presented.mode === "foot") ? "이동" : "이동 수단"
                                            color: root.cText2
                                            font.pixelSize: root.pxMeta
                                            font.weight: Font.Normal
                                        }
                                        DispatchTicker {
                                            objectName: "policeMobilityValue"
                                            textObjectName: "policeMobilityValueLine"
                                            Layout.minimumWidth: 0
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.fillWidth: true
                                            centerShortText: false
                                            text: root.mobilityText(mobilityBlock.presented)
                                            Accessible.name: root.mobilityText(mobilityBlock.presented) + (mobilityBlock.presented && mobilityBlock.presented.colorLabel
                                                ? ", " + root.koFactLabel(mobilityBlock.presented.colorLabel,"color") : "")
                                            color: mobilityBlock.presented ? root.factValueInk(mobilityBlock.presented.updatedAt, false) : root.cInkPrimary
                                            font.family: root.uiFont
                                            font.pixelSize: root.pxBody
                                            font.weight: Font.Medium
                                            pixelsPerSecond: 28
                                            Rectangle { objectName: "policeVehicleHighlight"; anchors.fill: parent; radius: 1; color: "white"; opacity: mobilityMotion.highlight; z: -1 }
                                        }
                                        HudText {
                                            objectName: "policeMobilityAge"
                                            Layout.alignment: Qt.AlignVCenter
                                            visible: false
                                            text: mobilityBlock.presented ? root.formatAge(mobilityBlock.presented.updatedAt, false) : ""
                                            font.pixelSize: root.pxAge
                                        }
                                    }

                                }
                                MotionBlock {
                                    id: locationBlock
                                    width: parent.width
                                    source: root.locationObj
                                    RowLayout {
                                        width: parent.width
                                        spacing: root.clueGap
                                        opacity: locationMotion.level
                                        transform: Translate { y: locationMotion.lift }
                                        FactMotion {
                                            id: locationMotion
                                            factKey: "location"
                                            available: locationBlock.presented !== null
                                            revision: JSON.stringify([locationBlock.presented && locationBlock.presented.place,
                                                locationBlock.presented && locationBlock.presented.updatedAt])
                                        }
                                        ClueIcon {
                                            objectName: "policeLocationGlyph"
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.preferredWidth: root.clueIconSize
                                            Layout.preferredHeight: root.clueIconSize
                                            name: root.locationIconName(locationBlock.presented)
                                        }
                                        HudText {
                                            objectName: "policeLocationLabel"
                                            Layout.alignment: Qt.AlignVCenter
                                            text: locationBlock.presented ? (locationBlock.presented.kind === "deployment" ? "배치 지점" : "확인 위치") : ""
                                            color: root.cText2
                                            font.pixelSize: root.pxMeta
                                            font.weight: Font.Normal
                                        }
                                        DispatchTicker {
                                            objectName: "policeLocationValue"
                                            Layout.minimumWidth: 0
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.fillWidth: true
                                            centerShortText: false
                                            text: locationBlock.presented ? root.koLocationLabel(locationBlock.presented.place) : ""
                                            color: locationBlock.presented ? root.factValueInk(locationBlock.presented.updatedAt, false) : root.cInkPrimary
                                            font.family: root.uiFont
                                            font.pixelSize: root.pxBody
                                            font.weight: Font.Medium
                                            pixelsPerSecond: 28
                                            Rectangle { objectName: "policeLocationHighlight"; anchors.fill: parent; radius: 1; color: "white"; opacity: locationMotion.highlight; z: -1 }
                                        }
                                        HudText {
                                            objectName: "policeLocationAge"
                                            Layout.alignment: Qt.AlignVCenter
                                            visible: false
                                            text: locationBlock.presented ? root.formatAge(locationBlock.presented.updatedAt, false) : ""
                                            font.pixelSize: root.pxAge
                                        }
                                    }
                                }
                                }

                                MotionBlock {
                                    id: appearanceBlock
                                    width: parent.width
                                    source: (root.appearanceColumns.length || root.threatObj) ? true : null
                                Column {
                                    objectName: "policeAppearanceSection"
                                    width: parent.width
                                    spacing: 4
                                    Item {
                                        id: appearanceHeader
                                        objectName: "policeAppearanceHeader"
                                        width: parent.width
                                        implicitHeight: Math.max(root.clueIconSize,Math.ceil(clothingMetrics.height),appearanceBadges.implicitHeight)
                                        ClueIcon {
                                            id: suspectsIcon
                                            name: "clue-pair"
                                            visible: root.appearanceHeadingCount
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        HudText {
                                            x: suspectsIcon.visible ? root.clueIconSize+root.clueGap : 0
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: Math.max(0,parent.width-x-(appearanceBadges.width > 0 ? appearanceBadges.width+8 : 0))
                                            elide: Text.ElideRight
                                            objectName: "policeAppearanceHeading"
                                            Accessible.name: text
                                            text: root.appearanceHeadingText
                                            horizontalAlignment: Text.AlignLeft
                                            color: root.cInkPrimary
                                            font.pixelSize: root.pxBody
                                            textFormat: Text.PlainText
                                        }
                                        RowLayout {
                                            id: appearanceBadges
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 6
                                            Rectangle {
                                                objectName: "policeThreatChip"
                                                Layout.alignment: Qt.AlignVCenter
                                                baselineOffset: threatText.y + threatText.baselineOffset
                                                visible: threatPresence.shown
                                                FactPresence { id: threatPresence; source: root.threatObj }
                                                opacity: threatPresence.level * threatMotion.level
                                                FactMotion {
                                                    id: threatMotion
                                                    factKey: "threat"
                                                    available: threatPresence.content !== null
                                                    revision: JSON.stringify(threatPresence.content)
                                                }
                                                implicitWidth: Math.ceil(threatText.implicitWidth) + 8
                                                implicitHeight: 16
                                                radius: 0
                                                color: root.cThreatBg
                                                border.width: 0
                                                HudText {
                                                    id: threatText
                                                    objectName: "policeThreatLabel"
                                                    anchors.centerIn: parent
                                                    text: threatPresence.content ? root.hudLabel(threatPresence.content.label) : ""
                                                    color: "#FFFFFF"
                                                    font.pixelSize: root.pxAge
                                                    font.weight: Font.Bold
                                                }
                                            }
                                            Rectangle {
                                                objectName: "policeIdentityBadge"
                                                visible: false
                                                implicitWidth: identityText.implicitWidth
                                                implicitHeight: 0
                                                HudText {
                                                    id: identityText
                                                    objectName: "policeIdentityLabel"
                                                    text: root.suspectsObj ? root.hudLabel(root.suspectsObj.label || "신원 확인") : "신원 확인"
                                                }
                                            }
                                        }
                                    }
                                    Item {
                                        id: peopleGrid
                                        objectName: "policePeopleGrid"
                                        width: parent.width
                                        // v1.1: one column; each person = name line (unless generic) + one sliding line.
                                        readonly property int columns: root.peopleColumns
                                        readonly property real targetColWidth: columns > 1 ? (width-24*(columns-1))/columns : width
                                        readonly property real rowHeight: (root.appearanceColumns.some(p => root.appearanceSubjectLabel(p) !== "용의자") ? Math.ceil(clothingMetrics.height)+2 : 0)
                                            + Math.max(0,...root.appearanceColumns.map(p => (root.appearanceText(p).length || !p.rows.length
                                                    ? Math.max(root.clueIconSize,Math.ceil(clothingMetrics.height)) + (p.rows.length ? 2 : 0) : 0)
                                                + (p.rows.length ? root.clothingRowCount*(root.clothingBandHeight("")+2)-2 : 0)))
                                        height: Math.max(0, root.personOffset(Math.ceil(root.appearanceColumns.length/columns)*columns)-8)
                                        Rectangle {
                                            // Faint centre line between the two suspect columns.
                                            objectName: "policePeopleColumnDivider"
                                            visible: peopleGrid.columns > 1
                                            // 65% of the people height, vertically centred.
                                            x: Math.round(peopleGrid.targetColWidth + 11.5); y: Math.round(peopleGrid.height*0.175)
                                            width: 1; height: Math.round(peopleGrid.height*0.65)
                                            color: root.cDivider
                                        }
                                        Repeater {
                                            model: peopleModel
                                            delegate: Item {
                                                id: personAppearance
                                                objectName: "policeAppearanceRow"
                                                required property var fact
                                                required property bool retiring
                                                required property int activeSlot
                                                readonly property var modelData: fact
                                                readonly property string subjectId: String(fact.subjectId || "unattributed")
                                                readonly property string columnKey: String(fact.columnKey)
                                                readonly property real updatedAt: fact.rows.length
                                                    ? Math.min(...fact.rows.map(r => r.updatedAt)) : Number(fact.updatedAt)
                                                DampedScalar { id: personX; target: (personAppearance.activeSlot%peopleGrid.columns)*(peopleGrid.targetColWidth+24); frozen: personAppearance.retiring }
                                                DampedScalar { id: personY; target: root.personOffset(personAppearance.activeSlot); frozen: personAppearance.retiring }
                                                visible: root.personBlockHeight(personAppearance.fact, personAppearance.activeSlot) > 0 || personAppearance.retiring
                                                DampedScalar { id: personW; target: peopleGrid.targetColWidth; frozen: personAppearance.retiring }
                                                x: personX.value
                                                y: personY.value
                                                width: personW.value
                                                height: personContent.implicitHeight
                                                FactPresence { id: personPresence; source: personAppearance.retiring ? null : personAppearance.fact; enterDelay: 40 }
                                                opacity: personPresence.level
                                                transform: Translate { x: (personAppearance.retiring ? 6 : 8)*(1-personPresence.level) }
                                                Timer {
                                                    interval: 90; running: personAppearance.retiring && !root.reducedMotion
                                                    onTriggered: root.finishPersonExit(personAppearance.columnKey)
                                                }
                                                Column {
                                                    id: personContent
                                                    // Text measures against its terminal column, while its
                                                    // centre follows the moving slot. Glyphs never scale.
                                                    width: personAppearance.retiring ? personAppearance.width : peopleGrid.targetColWidth
                                                    x: Math.round((personAppearance.width-width)/2)
                                                    spacing: 2
                                                    Item {
                                                        width: 0; height: 0
                                                        Rectangle {
                                                            objectName: "policePersonDivider"
                                                            visible: personAppearance.activeSlot >= peopleGrid.columns
                                                            x: 0; y: -5; width: 40; height: 1; color: root.cDivider
                                                        }
                                                    }
                                                    RowLayout {
                                                        width: parent.width
                                                        // Title = known appearance, else the original label. The generic
                                                        // "용의자" is not repeated under the suspect row.
                                                        visible: root.personTitleShown(personAppearance.fact, personAppearance.activeSlot)
                                                        DispatchTicker {
                                                            objectName: "policeAppearanceSubject"
                                                            Layout.fillWidth: true; Layout.minimumWidth: 0
                                                            centerShortText: false
                                                            text: root.personTitle(personAppearance.fact)
                                                            color: root.cInkPrimary
                                                            font.family: root.uiFont
                                                            font.pixelSize: root.pxBody
                                                            font.weight: Font.Medium
                                                            pixelsPerSecond: 28
                                                            running: !personAppearance.retiring
                                                        }
                                                        HudText { objectName: "policeAppearanceAge"; visible: false; text: root.formatAge(personAppearance.updatedAt,false) }
                                                    }
                                                    Item {
                                                        width: parent.width
                                                        height: Math.max(root.clueIconSize,personLine.height)
                                                        // v1.1 v2: appearance line carries the only identity icon.
                                                        visible: personLine.text.length > 0
                                                        ClueIcon { name: "clue-identity"; anchors.verticalCenter: parent.verticalCenter }
                                                    DispatchTicker {
                                                        id: personLine
                                                        objectName: "policeAppearanceDescription"
                                                        textObjectName: "policeAppearanceDescriptionLine"
                                                        x: root.clueIconSize+root.clueGap
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        width: parent.width-x
                                                        centerShortText: false
                                                        text: root.appearanceText(personAppearance.fact)
                                                        color: root.factValueInk(personAppearance.updatedAt,false)
                                                        font.family: root.uiFont
                                                        font.weight: Font.Medium
                                                        font.pixelSize: root.pxBody
                                                        pixelsPerSecond: 28
                                                        running: !personAppearance.retiring
                                                        resetKey: personAppearance.columnKey
                                                    }
                                                    }
                                                    HudText { objectName: "policeAppearanceMarking"; visible: false; text: "" }
                                                    Item {
                                                        width: parent.width
                                                        id: garmentArea
                                                        objectName: "policeClothingArea"
                                                        height: personAppearance.fact.rows.length
                                                            ? personAppearance.fact.rows.length*(root.clothingBandHeight("")+2)-2 : 0
                                                        Repeater {
                                                            // Keys keep delegates stable; each person's
                                                            // reported garments share equal-height slots.
                                                            model: ["headgear","top","fullBody","bottom"]
                                                            delegate: Item {
                                                                id: garment
                                                                required property string modelData
                                                                readonly property var part: personAppearance.fact.rows.find(r => r.part === modelData) || null
                                                                readonly property string subjectId: personAppearance.subjectId
                                                                readonly property string partKey: modelData
                                                                objectName: "policeClothingRow"
                                                                DampedScalar {
                                                                    id: garmentY
                                                                    target: garment.part ? (personAppearance.fact.rows.findIndex(r => r.part === garment.partKey)+0.5)
                                                                        *garmentArea.height/personAppearance.fact.rows.length-garment.height/2 : 0
                                                                    frozen: personAppearance.retiring || !garment.part
                                                                }
                                                                y: garmentY.value
                                                                width: personContent.width; height: root.clothingBandHeight(modelData)
                                                                FactPresence { id: garmentPresence; source: garment.part }
                                                                visible: garmentPresence.shown
                                                                opacity: garmentPresence.level * garmentMotion.level
                                                                transform: Translate { y: garmentMotion.lift }
                                                                Rectangle { objectName: "policeClothingHighlight"; anchors.fill: parent; radius: 1; color: "white"; opacity: garmentMotion.highlight; z: -1 }
                                                                FactMotion {
                                                                    id: garmentMotion; factKey: "clothing:"+garment.subjectId+":"+garment.partKey
                                                                    available: garment.part !== null
                                                                    revision: garment.part ? JSON.stringify([garment.part.description,garment.part.colorKey,garment.part.updatedAt]) : ""
                                                                }
                                                                ClueIcon {
                                                                    name: "clue-identity"
                                                                    // Garment rows keep the icon column empty (icon only on the appearance line).
                                                                    visible: false
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                }
                                                                FactText {
                                                                    objectName: "policeClothingDescription"
                                                                    x: root.clueIconSize + root.clueGap
                                                                    width: parent.width - x
                                                                    height: parent.height
                                                                    verticalAlignment: Text.AlignVCenter
                                                                    text: garmentPresence.content ? root.koFactLabel(garmentPresence.content.description, "clothing") : ""
                                                                    Accessible.name: garmentPresence.content ? root.koFactLabel(garmentPresence.content.description, "clothing") + (garmentPresence.content.colorLabel ? ", " + root.koFactLabel(garmentPresence.content.colorLabel, "color") : "") : ""
                                                                    horizontalAlignment: Text.AlignLeft
                                                                    elide: Text.ElideRight; wrapMode: Text.NoWrap
                                                                    inkKey: "clothing:"+garment.subjectId+":"+garment.partKey
                                                                    targetInk: garmentPresence.content ? root.clothingInk(garmentPresence.content) : root.cInkPrimary
                                                                    font.pixelSize: root.pxBody
                                                                    fontSizeMode: Text.HorizontalFit
                                                                    minimumPixelSize: 11
                                                                    textFormat: Text.PlainText
                                                                }
                                                                HudText { objectName: "policeClothingAge"; visible: false; text: garment.part ? root.formatAge(garment.part.updatedAt,false) : "" }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Column {
                                        objectName: "policeUnassignedClothing"
                                        width: parent.width
                                        visible: root.unassignedClothingRows.length > 0
                                        spacing: 2
                                        HudText {
                                            objectName: "policeUnassignedClothingTitle"
                                            text: "복장 (미확인)"
                                            color: root.cText2
                                            font.pixelSize: root.pxMeta
                                            font.weight: Font.Normal
                                        }
                                        Repeater {
                                            model: root.unassignedClothingRows
                                            delegate: Item {
                                                required property var modelData
                                                width: parent.width
                                                height: root.clothingBandHeight("")
                                                HudText {
                                                    objectName: "policeUnassignedClothingRow"
                                                    x: root.clueIconSize + root.clueGap
                                                    width: parent.width - x
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: modelData.description
                                                    color: root.clothingInk(modelData)
                                                    font.pixelSize: root.pxBody
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                    }
                                }

                                }
                            }
                            // --- ROW D: One height transition for the whole support region. ---
                            MotionBlock {
                                id: chipsSection
                                objectName: "policeSupportSection"
                                width: parent.width
                                bottomPadding: 3
                                source: root.showSuspectsChip && !(root.appearanceColumns.length || root.threatObj) || root.showDeploymentChip ? true : null
                                // Hairline only when fact/people rows sit between the header and support.
                                Rectangle {
                                    id: supportRule
                                    y: 7
                                    width: parent.width
                                    height: 1
                                    color: root.cDivider
                                    visible: root.showDeploymentChip && !root.isStandDown
                                        && (root.mobilityObj !== null || root.locationObj !== null
                                            || root.appearanceColumns.length > 0 || root.threatObj !== null)
                                }
                                Column {
                                    id: supportList
                                    y: supportRule.visible ? 12 : 8
                                    width: parent.width
                                    spacing: 6

                                    // General suspect chip (multiple / split / identified)
                                    Rectangle {
                                        objectName: "policeSuspectsChip"
                                        // Shown on the suspect row when people/threat are present.
                                        visible: root.showSuspectsChip && root.suspectsObj !== null
                                            && !(root.appearanceColumns.length || root.threatObj)
                                        opacity: suspectsMotion.level
                                        FactMotion {
                                            id: suspectsMotion
                                            factKey: "suspects"
                                            available: root.suspectsObj !== null
                                            revision: JSON.stringify(root.suspectsObj)
                                        }
                                        implicitWidth: susText.implicitWidth + root.clueIconSize + root.clueGap
                                        anchors.left: parent.left
                                        implicitHeight: root.clueIconSize
                                        color: "transparent"
                                        border.width: 0
                                        ClueIcon { name: "clue-pair"; anchors.verticalCenter: parent.verticalCenter }
                                        HudText {
                                            id: susText
                                            x: root.clueIconSize + root.clueGap
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: {
                                                if (!root.suspectsObj) return ""
                                                if (root.suspectsObj.label) return root.hudLabel(root.suspectsObj.label)
                                                switch (root.suspectsObj.state) {
                                                case "split":      return "⑂ 용의자 분산 이동"
                                                case "multiple":   return "◈ 다수 용의자"
                                                case "identified": return "◈ 신원 확인"
                                                default:           return ""
                                                }
                                            }
                                            color: root.cInkPrimary
                                            font.pixelSize: root.pxBody
                                        }
                                    }

                                    Item {
                                        id: supportUnits
                                        width: parent.width
                                        readonly property real spacing: 8
                                        // v1.1: labels pack from the left. Both share the widest label's
                                        // width (equal-width contract), never wider than half the row.
                                        readonly property int columns: Math.min(2,Math.max(1,root.deploymentItems.length))
                                        readonly property real unitWidth: Math.min((width-(columns-1)*spacing)/columns,root.deploymentChipNaturalWidth)
                                        // v1.1 v2: chips hug their own label and pack from the left.
                                        readonly property var slots: root.supportSlots(width)
                                        function slot(i) { return slots[Math.min(i, slots.length-1)] || {x: 0, y: 0, w: 0} }
                                        height: slots.length ? slots[slots.length-1].y + root.supportChipHeight : 0
                                        Repeater {
                                            model: deploymentModel
                                            delegate: Rectangle {
                                                id: depChip
                                                required property var fact
                                                required property bool retiring
                                                required property int activeSlot
                                                DampedScalar { id: unitX; target: supportUnits.slot(depChip.activeSlot).x; frozen: depChip.retiring }
                                                DampedScalar { id: unitY; target: supportUnits.slot(depChip.activeSlot).y; frozen: depChip.retiring }
                                                DampedScalar { id: unitW; target: supportUnits.slot(depChip.activeSlot).w; frozen: depChip.retiring }
                                                x: unitX.value
                                                y: unitY.value
                                                readonly property var modelData: fact
                                                property real arrivalGlow: 0
                                                FactPresence { id: deploymentPresence; source: depChip.retiring ? null : depChip.fact }
                                                opacity: (root.supportTransitionActive && root.supportNotice && root.supportNotice.unit === modelData.unit
                                                    ? root.supportTransitionProgress : deploymentPresence.level) * (phase === "unavailable" ? 0.5 : 1)
                                                transform: Translate { x: depChip.retiring ? 0 : 6*(1-deploymentPresence.level); y: deploymentPresence.lift }
                                                function emphasizeArrival() {
                                                    if (st === "on_scene" && !root.reducedMotion) {
                                                        arrivalPulse.stop(); arrivalGlow = 1; arrivalPulse.start()
                                                    }
                                                }
                                                Component.onCompleted: emphasizeArrival()
                                                onStChanged: emphasizeArrival()
                                                NumberAnimation { id: arrivalPulse; target: depChip; property: "arrivalGlow"; to: 0; duration: root.dur(220); easing.type: Easing.OutCubic }
                                                Connections {
                                                    target: root
                                                    function onReducedMotionChanged() { if (root.reducedMotion) { arrivalPulse.stop(); depChip.arrivalGlow = 0 } }
                                                }
                                                Timer {
                                                    interval: 90; running: depChip.retiring && !root.reducedMotion
                                                    onTriggered: root.finishDeploymentExit(depChip.modelData.unit)
                                                }
                                                FactMotion {
                                                    id: deploymentMotion
                                                    factKey: "deployment:" + depChip.modelData.unit
                                                    revision: JSON.stringify([depChip.modelData.stage, depChip.modelData.label,
                                                        depChip.modelData.updatedAt])
                                                }
                                                objectName: "policeDeploymentChip"
                                                readonly property string st: String(modelData.stage)
                                                readonly property string phase: root.supportPhase(st,modelData.unit,modelData.direction)
                                                readonly property bool urgent: phase === "on_scene"
                                                readonly property bool fresh: root.isFreshEnough(modelData.updatedAt)
                                                readonly property bool mobilizing: phase === "incoming"
                                                readonly property bool inactive: ["unavailable","withdrawn","leaving"].indexOf(phase) >= 0
                                                implicitWidth: supportUnits.slot(depChip.activeSlot).w
                                                width: unitW.value
                                                implicitHeight: root.supportChipHeight
                                                radius: 3
                                                // v1.1 v2 (C): label filled with the risk tone (same-colour 1px stroke).
                                                ToneTransition {
                                                    id: chipFill
                                                    targetColor: root.stageTone(depChip.st,depChip.modelData.unit,depChip.modelData.direction)
                                                }
                                                ToneTransition {
                                                    id: chipBorder
                                                    targetColor: root.stageTone(depChip.st,depChip.modelData.unit,depChip.modelData.direction)
                                                }
                                                color: chipFill.value
                                                border.width: 1
                                                border.color: chipBorder.value
                                                Rectangle {
                                                    // Arrival flash retired in v1.1 (no extra emphasis animation).
                                                    anchors.fill: parent; color: "transparent"; visible: false
                                                    radius: parent.radius; border.width: 0
                                                }
                                                RowLayout {
                                                    id: depRow
                                                    objectName: "policeDeploymentContent"
                                                    opacity: deploymentMotion.level
                                                    transform: Translate { y: deploymentMotion.lift }
                                                    anchors.centerIn: parent
                                                    anchors.alignWhenCentered: false
                                                    width: Math.max(0,Math.min(depChip.width-10,
                                                        Math.ceil(depLabel.implicitWidth)+21))
                                                    spacing: 4
                                                    ClueIcon {
                                                        Layout.alignment: Qt.AlignVCenter
                                                        Layout.preferredWidth: root.clueIconSize
                                                        Layout.preferredHeight: root.clueIconSize
                                                        name: root.stageIconName(depChip.st,depChip.modelData.unit,depChip.modelData.direction) + "-glyph"
                                                    }
                                                    HudText {
                                                        id: depLabel
                                                        objectName: "policeDeploymentLabel"
                                                        Accessible.name: text
                                                        Layout.alignment: Qt.AlignVCenter
                                                        Layout.fillWidth: true
                                                        Layout.minimumWidth: 0
                                                        text: root.stageLabel(depChip.modelData)
                                                        color: root.factValueInk(depChip.modelData.updatedAt, false)
                                                        elide: Text.ElideRight
                                                        font.pixelSize: root.pxBody
                                                        textFormat: Text.PlainText
                                                    }
                                                    HudText {
                                                        objectName: "policeDeploymentTime"
                                                        Layout.alignment: Qt.AlignVCenter
                                                        visible: false
                                                        text: root.formatAge(depChip.modelData.updatedAt, true)
                                                        color: root.ageInk(depChip.modelData.updatedAt)
                                                        font.pixelSize: Math.max(11, root.pxMeta - 1)
                                                        Layout.preferredWidth: root.chipAgeColumnWidth
                                                        Layout.minimumWidth: root.chipAgeColumnWidth
                                                        Layout.maximumWidth: root.chipAgeColumnWidth
                                                        horizontalAlignment: Text.AlignRight
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        HudCanvas {
                            objectName: "policeStatusOutline"
                            anchors.fill: parent
                            readonly property bool dashed: root.wantedOutline
                            readonly property color strokeColor: root.cFrameStroke
                            readonly property real strokeWidth: root.statusOutlineWidth
                            readonly property real cornerRadius: root.statusCornerRadius
                            visible: strokeWidth > 0
                            antialiasing: true
                            z: 5
                            onDashedChanged: requestPaint()
                            onStrokeColorChanged: requestPaint()
                            onStrokeWidthChanged: requestPaint()
                            onCornerRadiusChanged: requestPaint()
                            onPaint: ctx => {
                                if (width <= 2.1 && height <= 2.1) {
                                    ctx.fillStyle = strokeColor
                                    ctx.beginPath(); ctx.arc(width/2,height/2,Math.min(width,height)/2,0,Math.PI*2); ctx.fill()
                                    return
                                }
                                const inset = strokeWidth/2
                                const left = inset, top = inset, right = width-inset, bottom = height-inset
                                const r = Math.max(0,Math.min(cornerRadius-inset,(right-left)/2,(bottom-top)/2))
                                ctx.strokeStyle = strokeColor
                                ctx.lineWidth = strokeWidth
                                ctx.lineCap = "butt"
                                ctx.lineJoin = "round"
                                ctx.setLineDash(dashed ? [6,4] : [])
                                ctx.beginPath()
                                ctx.moveTo(left+r,top)
                                ctx.lineTo(right-r,top)
                                ctx.arc(right-r,top+r,r,-Math.PI/2,0)
                                ctx.lineTo(right,bottom-r)
                                ctx.arc(right-r,bottom-r,r,0,Math.PI/2)
                                ctx.lineTo(left+r,bottom)
                                ctx.arc(left+r,bottom-r,r,Math.PI/2,Math.PI)
                                ctx.lineTo(left,top+r)
                                ctx.arc(left+r,top+r,r,Math.PI,Math.PI*1.5)
                                ctx.closePath()
                                ctx.stroke()
                            }
                        }

                    }
                }

                // ===============================================================
                // 2. TRANSIENT MAJOR-EVENT BANNER (Auto-clears, never squats HUD)
                // ===============================================================
                Item {
                    id: majorEventWrapper
                    objectName: "policeMajorEvent"
                    x: root.bottomRight ? policeStack.width-width : 0
                    y: root.bottomRight ? topCaptionHost.height : statusSlot.height
                    width: statusWrapper.width
                    height: majorH.value
                    visible: height > 0 || majorPresence.shown
                    SidePresence { id: majorPresence; revealReady: majorEventWrapper.height+0.5 >= majorEventCard.nominalHeight+8 }
                    DampedScalar {
                        id: majorH
                        target: majorPresence.shown || root.supportTransitionActive ? majorEventCard.nominalHeight+8 : 0
                        deferred: root.geometryHolding && target < value
                        settleHidden: (!statusPresence.shown || statusPresence.entering)
                            && (!captionBoxTop.shown || root.captionOutsideStack || captionBoxTop.entering)
                    }

                    Rectangle {
                        id: majorEventCard
                        objectName: "policeSupportNoticeFrame"
                        readonly property bool videoCover: majorEventWrapper.visible && majorEventWrapper.opacity > 0.01
                        readonly property bool passiveVideoCover: true
                        readonly property real coverRadius: radius

                        // One progress drives the notice exit and the incoming chip.
                        readonly property real revealProgress: root.supportTransitionActive
                            ? 1-root.supportTransitionProgress : majorPresence.progress
                        readonly property bool isRadioReport: majorPresence.content !== null && majorPresence.content.kind === "radio_report"
                        readonly property bool isCritical: false
                        readonly property real remainFrac: majorPresence.content !== null
                            ? Math.max(0, Math.min(1, 1 - root.ageSec(majorPresence.content.updatedAt) / Math.max(1, 2)))
                            : 0

                        readonly property real nominalHeight: Math.ceil(majorRow.implicitHeight + 12)
                        x: root.bottomRight ? majorEventWrapper.width-width : 0
                        y: (root.bottomRight ? 0 : 8)+(nominalHeight-height)/2
                        visible: majorPresence.shown
                        width: root.revealWidth(majorEventWrapper.width,majorEventCard.revealProgress)
                        height: root.revealHeight(nominalHeight,majorEventCard.revealProgress)
                        radius: root.radiusPanel
                        color: isCritical ? root.cDangerBg : isRadioReport ? root.cPlateBg : root.cWarnBg
                        border.width: 0
                        border.color: isCritical ? root.wantedRed : isRadioReport ? root.cPlateStroke : root.cPlateStroke
                        clip: true

                        RowLayout {
                            id: majorRow
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 10
                            width: Math.max(0,majorEventWrapper.width-20)
                            spacing: 7

                            HudText {
                                text: majorPresence.content ? root.stageGlyph(majorPresence.content.stage,majorPresence.content.unit,majorPresence.content.direction) : ""
                                color: majorEventCard.isCritical ? root.wantedRed : root.cInkSecondary
                                font.pixelSize: root.pxBody
                            }

                            HudText {
                                Layout.fillWidth: true
                                text: majorPresence.content ? root.stageLabel(majorPresence.content) : ""
                                horizontalAlignment: Text.AlignHCenter
                                color: root.cInkPrimary
                                font.pixelSize: root.pxBody
                                elide: Text.ElideRight
                            }

                            HudText {
                                visible: true
                                text: majorPresence.content && root.isRoadblockUnit(majorPresence.content.unit) ? "도로 차단" : "지원"
                                color: majorEventCard.isCritical ? root.cInkSecondary : root.cInkSecondary
                                font.pixelSize: Math.max(11, root.pxMeta - 1)
                            }
                        }

                        // Calm draining bar (visual cue that this alert is temporary, zero flash)
                        Rectangle {
                            anchors.left: parent.left
                            anchors.bottom: parent.bottom
                            height: 2
                            width: parent.width * majorEventCard.remainFrac
                            color: majorEventCard.isCritical ? root.wantedRed : root.cInkSecondary
                            opacity: 0.85
                        }
                    }
                }

                // ===============================================================
                // 3. POLICE RADIO CAPTION STRIP (Above status at bottom-right)
                //    Left-aligned + width-stabilized for tentative fingerprint candidates.
                // ===============================================================
                Item {
                    id: topCaptionHost
                    objectName: "policeCaptionHost"
                    x: root.bottomRight ? policeStack.width-width : 0
                    y: root.bottomRight ? 0 : statusSlot.height+majorEventWrapper.height
                    visible: !root.captionOutsideStack
                    DampedScalar { id: captionGap; target: statusPresence.shown || majorPresence.shown ? 8 : 0 }
                    width: captionBoxTop.width
                    height: !root.captionOutsideStack && captionBoxTop.shown ? captionBoxTop.height+captionGap.value : 0
                }
            }

            // Keep the same instances when top entertainment subtitles
            // move the police stack above the native dialogue band.
            PoliceCaptionStack {
                id: captionBoxTop
                objectName: root.captionOutsideStack ? "policeFallbackCaption" : "policeCaptionStack"
                active: root.captionVisible
                x: root.captionOutsideStack ? videoStage.marginX : policeStack.x+topCaptionHost.x
                y: root.captionOutsideStack ? videoStage.height - Math.round(Math.max(videoStage.height * 0.255,
                    (root.hudScale > 0 ? root.bottomInset/root.hudScale : 0) + 20)) - height
                    : policeStack.y+topCaptionHost.y+(root.bottomRight ? 0 : captionGap.value)
                minWidth: root.captionMinWidth
                maxWidth: videoStage.captionMaxWidth
            }
        }
    }

    // =======================================================================
    // Reusable internal Police Radio Caption Plate (anti-jitter left-aligned)
    // =======================================================================
    component PoliceCaptionStack: Item {
        id: group
        property bool active: false
        property real minWidth: root.captionMinWidth
        property real maxWidth: root.captionWidthLimit
        property bool ready: false
        property var ordered: []
        readonly property var slots: [first, second, third]
        readonly property bool shown: slots.some(slot => slot.shown)
        readonly property bool entering: slots.every(slot => !slot.shown || slot.entering)
        width: Math.max(minWidth, ...slots.map(slot => slot.shown ? slot.width : 0))
        height: {
            const shownSlots = ordered.filter(slot => slot.shown)
            return shownSlots.reduce((height, slot, i) =>
                height + slot.rowSpace + (i < shownSlots.length-1 ? slot.rowGap : 0), 0)
        }
        visible: shown
        function rowY(slot) {
            let y = 0
            for (const previous of ordered) {
                if (previous === slot) break
                y += previous.rowSpace + previous.rowGap
            }
            return y
        }
        function sync() {
            if (!ready) return
            const incoming = active ? root.visibleCaptionInputs : []
            const keys = incoming.map(value => root.captionKey(value))
            for (const slot of slots) {
                const index = keys.indexOf(slot.assignedKey)
                slot.inputCaption = index < 0 ? null : incoming[index]
                if (index < 0 && !slot.shown) slot.assignedKey = ""
            }
            const next = []
            for (let i=0; i<keys.length; ++i) {
                let slot = slots.find(slot => slot.assignedKey === keys[i])
                if (!slot) {
                    slot = slots.find(slot => !slot.shown && !slot.assignedKey)
                    if (!slot) {
                        // Three physical rows: make room immediately on overflow.
                        // A survivor keeps its own plate and ticker.
                        slot = ordered.slice().reverse().find(slot => !slot.inputCaption)
                        slot.drop()
                    }
                    slot.assignedKey = keys[i]
                    slot.inputCaption = incoming[i]
                }
                next.push(slot)
            }
            // Hold a retiring row in place while it retracts. Its remaining
            // height drives the movement of its neighbours without overlap.
            for (let i=0; i<ordered.length; ++i) {
                const slot = ordered[i]
                if (slot.shown && !slot.inputCaption) next.splice(Math.min(i,next.length),0,slot)
            }
            ordered = next
        }
        onActiveChanged: Qt.callLater(sync)
        Connections { target: root; function onVisibleCaptionInputsChanged() { Qt.callLater(group.sync) } }
        Component.onCompleted: { ready=true; Qt.callLater(sync) }
        StackPlate { id: first; stack: group }
        StackPlate { id: second; stack: group }
        StackPlate { id: third; stack: group }
    }

    component StackPlate: PoliceCaptionPlate {
        id: row
        required property PoliceCaptionStack stack
        x: root.bottomRight ? stack.width-width : 0
        y: stack.rowY(row) + (root.bottomRight ? rowSpace-height : 0)
        active: inputCaption !== null
        // Older lines step back to 50%; the newest stays at full strength.
        opacity: stack.ordered.indexOf(row) > 0 ? 0.5 : 1
        Behavior on opacity { NumberAnimation { duration: root.dur(root.animEnterMs) } }
        minWidth: stack.minWidth
        maxWidth: stack.maxWidth
    }

    component PoliceCaptionPlate: Item {
        id: plate
        objectName: "policeCaptionPlate"
        property bool active: false
        property var inputCaption: null
        property string assignedKey: ""
        property real minWidth: root.captionMinWidth
        property real maxWidth: root.captionWidthLimit
        property bool ready: false
        property var presented: ({text:"", role:"", label:"", sourceText:"", showEnglish:false, provisional:false, richHtml:"", key:""})
        property var pending: null
        property string switchPhase: "idle"
        property bool roleSwitch: false
        property real fadeStartedAt: 0
        property int enterMs: 140
        property real bodyLevel: 1
        property real bodyShiftX: 0
        property real badgeLevel: 1
        property real badgeShiftY: 0
        property real channelPulse: 0
        property real iconPulse: 0
        readonly property bool shown: platePresence.shown
        readonly property bool entering: platePresence.entering
        readonly property real visibilityLevel: platePresence.progress
        readonly property real rowSpace: shown ? root.revealHeight(height,visibilityLevel) : 0
        readonly property real rowGap: shown ? 8*Math.min(1,visibilityLevel/0.36) : 0
        function drop() {
            inputCaption = null
            assignedKey = ""
            platePresence.dismiss()
        }
        SidePresence {
            id: platePresence
            active: plate.active
            onRetired: plate.clearPresentation()
        }
        property real layoutWidth: minWidth
        property real frameWidth: minWidth
        property real frameHeight: 32
        property real frameWidthTarget: minWidth
        property real frameHeightTarget: 32
        property bool instantSize: true
        readonly property string badgeText: presented.label || ""
        readonly property int horizontalPadding: 8
        // Speaker column: icon 16 + gap 4 + "화자:" (13, coloured, width 93%).
        readonly property real badgeReserve: Math.ceil(Math.max(...["상황실:", "경찰관:", "공중 지원:", "경찰 무전:"].map(label => speakerMetrics.advanceWidth(label)*root.radioStretch)))+20
        readonly property color channelInk: presented.role === "dispatcher" ? "#E9E0C6"
            : presented.role === "officer" ? "#91B6DF" : presented.role === "air_dispatch" ? "#7FC7D0" : "#BEC4CA"
        FontMetrics { id: speakerMetrics; font.family: root.uiFont; font.pixelSize: root.pxCaption; font.weight: Font.Medium; font.letterSpacing: root.pxCaption*root.radioTracking }
        ToneTransition { id: channelTone; targetColor: plate.channelInk; durationMs: 140 }

        function snapshot() {
            const c = inputCaption || {}, text = root.captionPlain(c), role = root.captionRole(c)
            const label = role === "dispatcher" ? "상황실" : role === "officer" ? "경찰관" : role === "air_dispatch" ? "공중 지원" : "경찰 무전"
            const provisional = c.provisional === true
            let richHtml = root.escapeHtml(text)
            if (provisional) richHtml = c.stableText || c.provisionalText
                ? "<font color=\""+root.cInkPrimary+"\">"+root.escapeHtml(c.stableText || "")+"</font><font color=\""+root.cInkProvisional+"\">"+root.escapeHtml(c.provisionalText || "")+"</font>"
                : "<font color=\""+root.cInkProvisional+"\">"+root.escapeHtml(text)+"</font>"
            const value = {text:text,role:role,label:label,sourceText:String(c.sourceText || ""),
                showEnglish:(root.showSourceText || c.showEnglish === true) && !!c.sourceText,
                provisional:provisional,richHtml:richHtml,identity:root.captionKey(c)}
            value.key = JSON.stringify([value.identity,text,role,value.sourceText,value.showEnglish,provisional])
            return value
        }
        function singleLine(text) {
            return String(text || "").replace(/[\r\n\u2028\u2029]+/g," ")
        }
        FontMetrics { id: chineseCaptionMetrics; font.family: root.uiFont; font.pixelSize: root.pxCaption; font.weight: Font.Medium; font.letterSpacing: root.pxCaption*root.radioTracking }
        FontMetrics { id: englishCaptionMetrics; font.family: root.englishFont; font.pixelSize: root.pxCaption; font.weight: Font.Medium; font.letterSpacing: root.pxCaption*root.radioTracking }
        FontMetrics { id: sourceMetrics; font.family: root.englishFont; font.pixelSize: root.pxSource; font.weight: Font.Normal; font.letterSpacing: root.pxSource*root.radioTracking }
        // The speaker column hugs "icon + 화자:" so the line follows right after it.
        function speakerWidth(value) {
            return value && value.label ? Math.ceil(root.clueIconSize+4+speakerMetrics.advanceWidth(value.label+":")*root.radioStretch) : 0
        }
        function measureWidth(value) {
            const metrics = root.captionFont(value.text) === root.uiFont ? chineseCaptionMetrics : englishCaptionMetrics
            const textWidth = Math.max(metrics.advanceWidth(singleLine(value.text)),
                value.showEnglish ? sourceMetrics.advanceWidth(singleLine(value.sourceText)) : 0)*root.radioStretch
            return Math.ceil(Math.min(maxWidth,Math.max(minWidth,
                textWidth+speakerWidth(value)+2*horizontalPadding+6)))
        }
        function fitWidth() {
            if (!ready || !active || !presented.text) return
            layoutWidth = Math.max(minWidth,measureWidth(presented))
            Qt.callLater(resizeFrame)
        }
        onMinWidthChanged: Qt.callLater(fitWidth)
        onMaxWidthChanged: Qt.callLater(fitWidth)
        function stopContentMotion() {
            bodyOut.stop(); bodyIn.stop(); badgeOut.stop(); badgeIn.stop()
            channelFlash.stop(); iconFlash.stop()
        }
        function clearPresentation() {
            stopContentMotion(); widthMorph.stop(); heightMorph.stop()
            pending = null; switchPhase = "idle"
            bodyLevel = 1; bodyShiftX = 0; badgeLevel = 1; badgeShiftY = 0
            channelPulse = 0; iconPulse = 0
            presented = {text:"",role:"",label:"",sourceText:"",showEnglish:false,provisional:false,richHtml:"",key:""}
        }
        function resizeFrame() {
            if (!ready || !active || switchPhase === "out") return
            const w = measureWidth(presented), h = Math.ceil(captionRow.implicitHeight+8)
            if (root.reducedMotion || instantSize) {
                widthMorph.stop(); heightMorph.stop()
                frameWidthTarget = w; frameHeightTarget = h
                frameWidth = w; frameHeight = h
            } else {
                if (frameWidthTarget !== w || (!widthMorph.running && Math.abs(frameWidth-w) > 0.01)) { widthMorph.stop(); frameWidthTarget = w; widthMorph.to = w; widthMorph.restart() }
                if (frameHeightTarget !== h || (!heightMorph.running && Math.abs(frameHeight-h) > 0.01)) { heightMorph.stop(); frameHeightTarget = h; heightMorph.to = h; heightMorph.restart() }
            }
        }
        function settle(value,animate,changedRole) {
            badgeOut.stop()
            const first = !presented.text
            const continuingCandidate = value.provisional && presented.provisional && value.role === presented.role
            const newWidth = measureWidth(value)
            const candidateWidth = Math.min(maxWidth,Math.ceil(newWidth/48)*48)
            const oldWidth = layoutWidth
            presented = value; pending = null
            layoutWidth = value.provisional ? Math.max(continuingCandidate ? oldWidth : 0,candidateWidth) : Math.max(minWidth,newWidth)
            roleSwitch = changedRole
            enterMs = changedRole ? 140 : 120
            instantSize = !animate && (!value.provisional || first)
            switchPhase = animate ? "in" : "idle"
            if (animate) {
                bodyLevel = 0; bodyShiftX = changedRole ? -6 : -4
                bodyIn.restart()
                if (changedRole) { badgeIn.stop(); badgeLevel = 0; badgeShiftY = 5; badgeIn.restart(); channelFlash.restart() }
                iconFlash.restart()
            } else {
                stopContentMotion()
                bodyLevel = 1; bodyShiftX = 0; badgeLevel = 1; badgeShiftY = 0
                channelPulse = 0; iconPulse = 0
            }
            Qt.callLater(resizeFrame)
        }
        function commitPending() {
            if (!active || !pending) return
            settle(pending,!root.reducedMotion,pending.role !== presented.role)
        }
        function receiveCaption() {
            if (!ready) return
            if (!active || !inputCaption) return
            const value = snapshot()
            if (value.key === presented.key) {
                if (switchPhase === "out") { stopContentMotion(); pending = null; switchPhase = "idle"; bodyLevel = 1; bodyShiftX = 0; badgeLevel = 1; badgeShiftY = 0; Qt.callLater(resizeFrame) }
                return
            }
            if (root.reducedMotion || value.provisional || !presented.text) {
                settle(value,false,value.role !== presented.role)
                return
            }
            if (pending && value.key === pending.key) return
            pending = value
            const changedRole = value.role !== presented.role
            roleSwitch = changedRole
            if (switchPhase !== "out") {
                bodyIn.stop(); bodyOut.stop(); widthMorph.stop(); heightMorph.stop()
                switchPhase = "out"; fadeStartedAt = Date.now()
                bodyOut.restart()
            }
            if (changedRole && !badgeOut.running) {
                badgeIn.stop(); badgeOut.duration = Math.max(1,60-(Date.now()-fadeStartedAt)); badgeOut.restart()
            }
            if (!changedRole && badgeOut.running) { badgeOut.stop(); badgeLevel = 1; badgeShiftY = 0 }
        }
        function finishMotionNow() {
            if (!active) { clearPresentation(); return }
            const value = snapshot()
            if (value.key !== presented.key) { settle(value,false,false); return }
            stopContentMotion(); pending = null; switchPhase = "idle"
            bodyLevel = 1; bodyShiftX = 0; badgeLevel = 1; badgeShiftY = 0
            channelPulse = 0; iconPulse = 0; instantSize = true
            resizeFrame()
        }

        NumberAnimation { id: bodyOut; target: plate; property: "bodyLevel"; to: 0; duration: 60; onFinished: plate.commitPending() }
        NumberAnimation { id: badgeOut; target: plate; property: "badgeLevel"; to: 0; duration: 60 }
        ParallelAnimation {
            id: bodyIn
            NumberAnimation { target: plate; property: "bodyLevel"; to: 1; duration: plate.enterMs; easing.type: Easing.OutCubic }
            NumberAnimation { target: plate; property: "bodyShiftX"; to: 0; duration: plate.enterMs; easing.type: Easing.OutCubic }
            onFinished: { if (plate.switchPhase === "in") plate.switchPhase = "idle" }
        }
        ParallelAnimation {
            id: badgeIn
            NumberAnimation { target: plate; property: "badgeLevel"; to: 1; duration: 140; easing.type: Easing.OutCubic }
            NumberAnimation { target: plate; property: "badgeShiftY"; to: 0; duration: 140; easing.type: Easing.OutCubic }
        }
        NumberAnimation { id: channelFlash; target: plate; property: "channelPulse"; from: 1; to: 0; duration: 140; easing.type: Easing.OutCubic }
        NumberAnimation { id: iconFlash; target: plate; property: "iconPulse"; from: 1; to: 0; duration: 140; easing.type: Easing.OutCubic }
        NumberAnimation { id: widthMorph; target: plate; property: "frameWidth"; duration: plate.enterMs; easing.type: Easing.OutCubic }
        NumberAnimation { id: heightMorph; target: plate; property: "frameHeight"; duration: plate.enterMs; easing.type: Easing.OutCubic }
        Connections {
            target: root
            function onShowSourceTextChanged() { Qt.callLater(plate.receiveCaption) }
            function onUiFontChanged() { Qt.callLater(plate.fitWidth) }
            function onEnglishFontChanged() { Qt.callLater(plate.fitWidth) }
            function onReducedMotionChanged() {
                if (root.reducedMotion) {
                    plate.finishMotionNow()
                }
            }
        }
        onInputCaptionChanged: Qt.callLater(receiveCaption)
        onActiveChanged: {
            if (!ready) return
            if (active) Qt.callLater(receiveCaption)
            else { stopContentMotion(); pending = null; switchPhase = "idle" }
        }
        Component.onCompleted: { ready = true; Qt.callLater(receiveCaption) }
        width: Math.min(maxWidth,Math.max(minWidth,frameWidth))
        height: Math.ceil(frameHeight)
        visible: shown

        Rectangle {
            id: bgRect
            objectName: "policeCaptionSurface"
            readonly property bool videoCover: plate.visible && plate.opacity > 0.01
            readonly property bool passiveVideoCover: true
            readonly property real coverRadius: radius

            x: 0
            y: root.bottomRight ? plate.height-height : 0
            width: root.revealWidth(plate.width,platePresence.progress)
            height: plate.rowSpace
            radius: root.captionCornerRadius
            color: root.cCaptionBg
            border.width: 0
            clip: true

            // Left police-channel rail (cool steel-blue: distinct from GameSub pink & story white)
            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 0
                objectName: "policeCaptionChannelRail"
                anchors.topMargin: root.captionCornerRadius
                anchors.bottomMargin: root.captionCornerRadius
                color: plate.presented.provisional ? root.cRadioDraft : channelTone.value
                opacity: 0.72 + 0.28*plate.channelPulse
            }

            RowLayout {
                id: captionRow
                anchors.left: parent.left
                width: Math.max(0,plate.layoutWidth-2*plate.horizontalPadding)
                height: implicitHeight
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: plate.horizontalPadding
                onImplicitHeightChanged: Qt.callLater(plate.resizeFrame)
                spacing: 6

                // Radio channel identity tag (clearly marks Police Radio vs NPC dialogue)
                Item {
                    id: badgeCol
                    objectName: "policeCaptionIdentityLayer"
                    opacity: plate.badgeLevel
                    transform: Translate { y: plate.badgeShiftY }
                    visible: !!plate.presented.text
                    Layout.preferredWidth: plate.speakerWidth(plate.presented)
                    Layout.minimumWidth: plate.speakerWidth(plate.presented)
                    Layout.maximumWidth: plate.speakerWidth(plate.presented)
                    implicitHeight: channelBadge.implicitHeight + (badgeNote.visible ? 2*(badgeNote.implicitHeight+2) : 0)
                    Layout.alignment: Qt.AlignVCenter
                    // Center the badge itself; its page/draft note stays below.

                    Rectangle {
                        id: channelBadge
                        objectName: "policeCaptionBadge"
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        width: speakerContent.width
                        implicitHeight: Math.ceil(speakerContent.height)
                        radius: 0
                        color: "transparent"
                        border.width: 0

                        Item {
                            id: speakerContent
                            objectName: "policeCaptionSpeakerContent"
                            anchors.centerIn: parent
                            width: root.clueIconSize + 4 + captionBadgeLabel.implicitWidth*root.radioStretch
                            height: Math.max(root.clueIconSize, captionBadgeLabel.inkHeight)

                            ClueIcon {
                                objectName: "policeCaptionSpeakerIcon"
                                x: 0
                                anchors.verticalCenter: parent.verticalCenter
                                name: root.speakerIconName(plate.presented.role)
                            }

                            HudText {
                                id: captionBadgeLabel
                                objectName: "policeCaptionBadgeLabel"
                                readonly property rect inkBounds: speakerMetrics.tightBoundingRect(text.split("\n")[0] || "국")
                                readonly property real inkHeight: inkBounds.height + Math.max(0,lineCount-1)*lineHeight
                                x: root.clueIconSize + 4
                                y: (parent.height-inkHeight)/2 - baselineOffset - inkBounds.y
                                transform: Scale { xScale: root.radioStretch }
                                text: plate.badgeText ? plate.badgeText + ":" : ""
                                horizontalAlignment: Text.AlignLeft
                                lineHeightMode: Text.FixedHeight
                                lineHeight: Math.ceil(speakerMetrics.height)
                                color: plate.presented.provisional ? root.cInkMuted : plate.channelInk
                                font.pixelSize: root.pxCaption
                                font.letterSpacing: root.pxCaption*root.radioTracking
                            }
                        }
                    }

                    HudText {
                        id: badgeNote
                        visible: plate.presented.provisional
                        anchors.top: channelBadge.bottom
                        anchors.topMargin: 2
                        anchors.horizontalCenter: channelBadge.horizontalCenter
                        text: "잠정"
                        color: root.cInkMuted
                        font.pixelSize: 11
                    }
                }

                // Left-anchored text block: confirmed prefix never moves horizontally!
                Column {
                    objectName: "policeCaptionBodyLayer"
                    opacity: plate.bodyLevel
                    transform: Translate { x: plate.bodyShiftX }
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 1

                    DispatchTicker {
                        objectName: "policeCaptionPrimaryTicker"
                        layoutSettled: !widthMorph.running && !heightMorph.running
                        width: parent.width
                        text: plate.singleLine(plate.presented.text)
                        richText: plate.presented.provisional ? plate.singleLine(plate.presented.richHtml) : root.escapeHtml(text)
                        textObjectName: "policeCaptionPrimaryLine"
                        color: root.cInkPrimary
                        font.family: root.captionFont(text)
                        font.pixelSize: root.pxCaption
                        font.weight: Font.Medium
                        font.letterSpacing: root.pxCaption*root.radioTracking
                        xStretch: root.radioStretch
                        centerShortText: false
                        running: plate.active && plate.switchPhase !== "out"
                        // Fit one complete pass inside the presenter's bounded
                        // reading lifetime, including pauses at both ends.
                        pixelsPerSecond: Math.max(42,overflow/Math.max(1,
                            Math.min(60,Math.max(4,2.5+String(plate.presented.text).length/4))-3.2))
                        resetKey: plate.presented.key
                    }
                    DispatchTicker {
                        objectName: "policeCaptionSourceTicker"
                        visible: plate.presented.showEnglish && text.length > 0
                        layoutSettled: !widthMorph.running && !heightMorph.running
                        width: parent.width
                        text: plate.singleLine(plate.presented.sourceText)
                        textObjectName: "policeCaptionSourceLine"
                        color: root.cSourceText
                        font.family: root.englishFont
                        font.pixelSize: root.pxSource
                        font.weight: Font.Normal
                        font.letterSpacing: root.pxSource*root.radioTracking
                        xStretch: root.radioStretch
                        centerShortText: false
                        running: plate.active && plate.switchPhase !== "out" && visible
                        pixelsPerSecond: Math.max(42,overflow/Math.max(1,
                            Math.min(60,Math.max(4,2.5+String(plate.presented.text).length/4))-3.2))
                        resetKey: plate.presented.key
                    }
                }
            }
            Rectangle {
                objectName: "policeCaptionOutline"
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: 1
                readonly property color strokeColor: root.cCaptionStroke
                border.color: strokeColor
                z: 5
            }

        }
    }
}
