// Pages on the existing spatial selector. All edits are on the game tick;
// preview rendering uses the live firearm and the tracked inspection result.
class VRCalibrationPanel extends Object;

// Ordinary recenter producers use 1; only this panel owns capture requests.
const BASELINE_CAPTURE_REQUEST = 2;

var VRHandsBridge Bridge;
var bool bPracticeShown;
var KFWeapon PendingWeapon;
var int PendingHand;
var float PendingUntil;
var float DownrangeTargetDistance;
var float WristDwellTime[2];
var int WristInspectingMask;
// The wrist HUD cannot be observed while this page is open: native
// SpatialHud::Update drops the reveal whenever selectorActive is set, and
// VRDualHandInput raises NativeSelectorCapture for the whole time a selector is
// on screen. So the preview is an explicit, announced window in which the menu
// closes, the real native detector runs unsuppressed, and the page comes back
// with what it saw. Nothing here relaxes the suppression itself.
var float WristPreviewUntil;
var bool bWristPreviewPending, bWristPreviewDone;
var int WristPreviewSeenMask, WristPreviewHand;
// The baseline capture is asynchronous: script only raises the request and the
// controller tick performs it, so report the achieved baseline once the native
// calibration epoch moves rather than claiming success at the button press.
var int PendingCaptureEpoch;
var bool bCaptureSeatedPosture, bCapturePreviousSeatedPlay;
var float PendingCaptureUntil;
// Practice() used to sweep every actor in the level on every frame of ordinary
// play, because the "has practice started yet" poll never stops while practice
// is off. Hold the result and re-sweep at most twice a second.
var VRPracticeRange CachedRange;
var float NextPracticeScan;
// HOLSTER FIT, Arizona Sunshine 2's belt calibration: the menu closes, the
// player drops both hands to the hips, and a steady half second of that pose
// sets the sidearm holsters (docs/re/ARIZONA_SUNSHINE_2_RIG.md).

// GUN FIT by gesture: while the square GUN FIT page is open, the free hand
// squeezing the held gun's barrel turns the gun in the gun hand; the aim
// offset follows and is saved on release. Directions are in the gun hand's
// raw controller frame, the frame the offset itself rotates in.
var int FitGunHand, FitGrabHand, FitGripMask;
var vector FitStartDir, FitStartUp;
var quat FitStartCorrection;
// Grab-to-place (VR menu): -1 off, 0 the VR menu panel, 1 the gun's ammo
// counter, 2 the wristwatch. Runs on the PlacePage hint selector.
var int PlaceKind, PlaceGrabHand, PlaceGripMask, PlaceStickDir;
var float PlaceStickTime;
var vector PlaceAxisForward, PlaceAxisRight, PlaceAxisUp;
var vector PlaceGrabStart, PlaceStartVec, PlaceStartDir;
var quat PlaceGrabRelQ;

var int SandboxZedIndex, SandboxCount;
var name PendingSandboxWeapon;
var float PendingSandboxUntil;
var Pawn PendingSandboxPawn;

function bool SandboxActive()
{
    local VRPracticeRange Range;
    Range = Practice();
    return (Range != None && Range.bSandbox) || (Bridge != None && Bridge.NetworkSandboxActive());
}

function SandboxCommand(string Command)
{
    local VRPracticeRange Range;
    if (Bridge == None || Bridge.PC == None) return;
    if (Bridge.NetworkPracticeAvailable()) { Bridge.RequestNetworkPractice(Command); return; }
    Range = Practice(true);
    if (Range == None && Command == "sandbox") Range = Bridge.PC.Spawn(class'VRPracticeRange', Bridge.PC);
    if (Range == None) return;
    Range.HandleCommand(Command, Bridge.PC);
    if (Range.bActive)
    {
        CachedRange = Range;
        if (Range.bSandbox) bPracticeShown = true;
    }
    else Range.Destroy();
}

function UpdateSandboxGrant()
{
    local KFWeapon W;
    if (PendingSandboxWeapon == '') return;
    if (!SandboxActive() || Bridge.Human == None || Bridge.Human != PendingSandboxPawn
        || Bridge.Human.Health <= 0 || Bridge.WorldInfo.RealTimeSeconds > PendingSandboxUntil)
    {
        Bridge.PC.ClientMessage("That weapon couldn't be handed out. Check the server message or equip it again.");
        PendingSandboxWeapon = ''; PendingSandboxPawn = None;
        return;
    }
    if (Bridge.Human.InvManager == None) return;
    foreach Bridge.Human.InvManager.InventoryActors(class'KFWeapon', W)
    {
        if (W.Class.Name != PendingSandboxWeapon) continue;
        W.Class.static.TriggerAsyncContentLoad(W.Class);
        if (Bridge.HandInventory == None || !Bridge.HandInventory.CanDraw(W)) return;
        PendingWeapon = W;
        PendingUntil = PendingSandboxUntil;
        PendingSandboxWeapon = ''; PendingSandboxPawn = None;
        return;
    }
}

function bool IsWristInspecting(int H)
{
    return (WristInspectingMask & (1 << H)) != 0;
}

function SetWristInspecting(int H, bool Value)
{
    if (Value) WristInspectingMask = WristInspectingMask | (1 << H);
    else WristInspectingMask = WristInspectingMask & ~(1 << H);
}

function bool RangeUsable(VRPracticeRange Range)
{
    return Range != None && !Range.bDeleteMe && Range.bActive
        && (Range.PC == None || Range.PC == Bridge.PC);
}

// bForce skips the rescan throttle for direct user input, where a stale None
// would bounce the open practice page back to the root menu.
function VRPracticeRange Practice(optional bool bForce)
{
    local VRDemo Demo;
    local VRPracticeRange Range;

    if (Bridge == None || Bridge.WorldInfo == None) return None;
    if (RangeUsable(CachedRange)) return CachedRange;
    CachedRange = None;
    if (!bForce && Bridge.WorldInfo.RealTimeSeconds < NextPracticeScan) return None;
    NextPracticeScan = Bridge.WorldInfo.RealTimeSeconds + 0.5;

    foreach Bridge.WorldInfo.AllActors(class'VRDemo', Demo)
        if (Demo.DemoController == Bridge.PC && !Demo.bNormalGame && RangeUsable(Demo.PracticeRange))
        {
            CachedRange = Demo.PracticeRange;
            return CachedRange;
        }
    foreach Bridge.WorldInfo.AllActors(class'VRPracticeRange', Range)
        if (RangeUsable(Range))
        {
            CachedRange = Range;
            return CachedRange;
        }
    // A completed sweep found nothing, so practice really has ended. Arm the
    // auto-open again; without this, leaving and re-entering practice never
    // brought the panel back for the rest of the session.
    bPracticeShown = false;
    return None;
}

// Rendered every frame, so it reads the cached range and never forces a sweep.
function bool PracticeInvulnerable()
{
    local VRPracticeRange Range;
    Range = Practice();
    if (Range != None) return Range.IsInvulnerable();
    if (Bridge != None && Bridge.NetworkPracticeActive()) return Bridge.NetworkPracticeInvulnerable();
    return Bridge != None && Bridge.PC != None && Bridge.PC.bGodMode;
}

// The utilities wheel's god mode tile. Practice owns god mode while it runs,
// so the tile follows and drives the practice invulnerability then.
function bool GodModeOn()
{
    if (Practice() != None || (Bridge != None && Bridge.NetworkPracticeActive())) return PracticeInvulnerable();
    if (Bridge != None && Bridge.NetworkPracticeAvailable()) return Bridge.NetworkGodMode();
    return Bridge != None && Bridge.PC != None && Bridge.PC.bGodMode;
}

function ToggleGodMode()
{
    local VRPracticeRange Range;
    if (Bridge == None || Bridge.PC == None) return;
    Range = Practice();
    if (Range != None) Range.SetInvulnerable(!Range.IsInvulnerable());
    else if (Bridge.NetworkPracticeActive()) Bridge.RequestNetworkPractice(PracticeInvulnerable() ? "damage" : "invuln");
    else if (Bridge.NetworkPracticeAvailable()) Bridge.RequestNetworkGodMode(!Bridge.NetworkGodMode());
    else Bridge.PC.bGodMode = !Bridge.PC.bGodMode;
}

// True when the practice page has something to drive: a local range, or on a
// network client the server's range. A client that has asked to start one is
// shown the page straight away; its tiles send commands either way.
function bool PracticeReachable()
{
    if (Practice(true) != None) return true;
    return Bridge != None && Bridge.NetworkPracticeAvailable();
}

function bool StartPractice()
{
    local VRPracticeRange Range;
    if (Bridge == None || Bridge.PC == None) return false;
    if (Bridge.NetworkPracticeAvailable())
    {
        if (!Bridge.NetworkPracticeActive()) return Bridge.RequestNetworkPractice("on");
        return true;
    }
    Range = Practice(true);
    if (Range == None) Range = Bridge.PC.Spawn(class'VRPracticeRange', Bridge.PC);
    if (Range == None) return false;
    if (!Range.bActive) Range.HandleCommand("on", Bridge.PC);
    if (!Range.bActive)
    {
        Range.Destroy();
        return false;
    }
    CachedRange = Range;
    bPracticeShown = true;
    return true;
}

// The practice page's commands on a network client, by row and hand.
function bool ActivateNetworkPractice(VRHandSelector S, int H, int Row)
{
    if (Row == 0) { Bridge.RequestNetworkPractice(H == 0 ? "dummy ClotC" : "horde"); return false; }
    if (Row == 1) { Bridge.RequestNetworkPractice(H == 0 ? "patient" : "reset"); return false; }
    if (Row == 2) { Bridge.RequestNetworkPractice(H == 0 ? "clear" : "resetrange"); return false; }
    if (Row == 3 && H == 0) { S.MenuPage = 5; return false; }
    if (Row == 3 && H == 1) { Bridge.RequestNetworkPractice("refill"); return false; }
    if (Row == 4 && H == 0) { S.MenuPage = 1; return false; }
    if (Row == 4 && H == 1) { Bridge.RequestNetworkPractice("off"); return true; }
    if (Row == 5 && H == 0)
    {
        Bridge.RequestNetworkPractice(PracticeInvulnerable() ? "damage" : "invuln");
        return false;
    }
    if (Row == 5 && H == 1) { S.MenuPage = 0; S.bUtilities = false; return false; }
    return false;
}

function int GetArmoryProfileCount()
{
    if (Bridge == None) return 0;
    return Bridge.WeaponProfiles.Length;
}

function Update()
{
    local VRDualHandInput I;
    local int H;

    if (Bridge == None) return;
    I = Bridge.HandInventory != None ? Bridge.HandInventory.Input : None;
    UpdateSandboxGrant();

    if (PendingWeapon != None)
    {
        if (Bridge.HandInventory != None && Bridge.HandInventory.CanDraw(PendingWeapon))
        {
            if (Bridge.HandInventory.Draw(PendingHand, PendingWeapon))
            {
                Bridge.Hands[PendingHand].bTriggerArmed = false;
                if (I != None)
                {
                    I.RefreshWeapon(PendingHand);
                    Bridge.HandInventory.PlaceAll();
                }
            }
            PendingWeapon = None;
        }
        else if (Bridge.WorldInfo.RealTimeSeconds > PendingUntil
            || Bridge.HandInventory == None
            || Bridge.HandInventory.Registry == None
            || !Bridge.HandInventory.Registry.IsOwned(PendingWeapon))
        {
            PendingWeapon = None;
        }
    }

    UpdateWristInspection(0.016);
    UpdateBaselineCapture();
    UpdateFitGesture();
    UpdatePlacement();

    // The preview deliberately closed the menu; bring the page back with the
    // result whether or not a wrist was ever seen, so there is no dead end.
    if (bWristPreviewPending && Bridge.WorldInfo != None
        && Bridge.WorldInfo.RealTimeSeconds >= WristPreviewUntil)
    {
        bWristPreviewPending = false;
        bWristPreviewDone = true;
        ReopenCalibration(2);
    }

    if (!bPracticeShown && Practice() != None && I != None && I.ContextValid())
    {
        H = 1 - Clamp(Bridge.MovementHand, 0, 1);
        if ((Bridge.NativeValidMask & (1 << H)) != 0)
        {
            I.InputState[H].bSelectorOpen = true;
            I.EnsureSelectors();
            if (I.Selectors[H] != None)
            {
                I.Selectors[H].OpenSelection();
                I.Selectors[H].MenuPage = 4;
                I.bSelectionArmed = false;
                I.EndSprint();
                bPracticeShown = true;
            }
        }
    }
}

// Bits of NativeHudMask, mapped back to the hand whose wrist reveal produced
// them. SpatialHud.cpp builds panel 1 from the left wrist and panel 2 from the
// right; panel 0 is the status plate, which rides the free/support wrist chosen
// by HudWeaponMask and WeaponHand exactly as the native side chooses it.
function int NativeWristMask()
{
    local int Mask, StatusHand, Held;

    if (Bridge == None) return 0;
    Mask = ((Bridge.NativeHudMask & 2) != 0 ? 1 : 0) | ((Bridge.NativeHudMask & 4) != 0 ? 2 : 0);
    if ((Bridge.NativeHudMask & 1) != 0)
    {
        Held = Bridge.HudWeaponMask & 3;
        if (Held == 1) StatusHand = 1;
        else if (Held == 2) StatusHand = 0;
        else StatusHand = 1 - Clamp(Bridge.WeaponHand, 0, 1);
        Mask = Mask | (1 << StatusHand);
    }
    return Mask;
}

// A short confirmation hold on the native signal only. The geometry, palm axes,
// gaze and suppression gates all stay in SpatialHud.cpp; this no longer
// re-derives any of them.
function UpdateWristInspection(float DeltaTime)
{
    local int H, Mask;

    if (Bridge == None) return;
    Mask = NativeWristMask();

    for (H = 0; H < 2; ++H)
    {
        if ((Mask & (1 << H)) != 0)
        {
            WristDwellTime[H] += DeltaTime;
            if (WristDwellTime[H] >= 0.12) SetWristInspecting(H, true);
        }
        else
        {
            WristDwellTime[H] = 0;
            SetWristInspecting(H, false);
        }
        if (bWristPreviewPending && IsWristInspecting(H))
            WristPreviewSeenMask = WristPreviewSeenMask | (1 << H);
    }
}

function StartWristPreview(VRHandSelector S)
{
    if (Bridge == None || Bridge.WorldInfo == None) return;
    WristPreviewHand = (S != None) ? Clamp(S.Hand, 0, 1) : 1 - Clamp(Bridge.MovementHand, 0, 1);
    WristPreviewSeenMask = 0;
    bWristPreviewDone = false;
    bWristPreviewPending = true;
    WristPreviewUntil = Bridge.WorldInfo.RealTimeSeconds + 8.0;
    WristDwellTime[0] = 0;
    WristDwellTime[1] = 0;
    WristInspectingMask = 0;
    DisarmTriggers();
    if (Bridge.PC != None)
        Bridge.PC.ClientMessage("Watch preview: the menu hides for 8 seconds. Turn a palm toward you.");
}



// Reopens this page on the hand that asked for the preview, using the same
// route the practice auto-open uses. Any missing piece simply ends the preview;
// the user is never left without a menu and never with an armed trigger.
function bool ReopenCalibration(int Page)
{
    local VRDualHandInput I;
    local int H;

    if (Bridge == None || Bridge.HandInventory == None) return false;
    I = Bridge.HandInventory.Input;
    if (I == None || !I.ContextValid()) return false;
    H = Clamp(WristPreviewHand, 0, 1);
    if ((Bridge.NativeValidMask & (1 << H)) == 0) return false;

    I.InputState[H].bSelectorOpen = true;
    I.EnsureSelectors();
    if (I.Selectors[H] == None) { I.InputState[H].bSelectorOpen = false; return false; }
    I.Selectors[H].OpenSelection();
    if (Page >= 100)
    {
        // Grab-to-place: 100 menu panel, 101 ammo counter, 102 watch.
        BeginPlacement(Page - 100, I.Selectors[H]);
        I.Selectors[H].EnterPage(class'VRHandSelector'.const.PlacePage);
    }
    else if (Page == 1) I.Selectors[H].EnterPage(Page);
    else I.Selectors[H].MenuPage = Page;
    I.bSelectionArmed = false;
    I.EndSprint();
    DisarmTriggers();
    return true;
}

function float PlacementValue(name Key)
{
    local VRSessionUI Session;
    Session = Bridge.MenuSession();
    if (Key == 'Distance') return Session != None ? Session.SpatialMenuDistance : Bridge.SpatialMenuDistance;
    if (Key == 'Height') return Session != None ? Session.SpatialMenuHeight : Bridge.SpatialMenuHeight;
    return Session != None ? Session.SpatialMenuScale : Bridge.SpatialMenuScale;
}

function EditPlacement(int Axis, float Step, optional bool bReset)
{
    local VRSessionUI Session;
    local float Distance, Height, Scale;
    Distance = bReset ? 1.5 : FClamp(PlacementValue('Distance') + (Axis == 0 ? Step * 0.1 : 0.0), 0.6, 3);
    Height = bReset ? 0.0 : FClamp(PlacementValue('Height') + (Axis == 1 ? Step * 0.05 : 0.0), -0.8, 0.5);
    Scale = bReset ? 1.0 : FClamp(PlacementValue('Scale') + (Axis == 2 ? Step * 0.1 : 0.0), 0.5, 1.5);
    Session = Bridge.MenuSession();
    if (Session != None) Session.SetMenuPlacement(Distance, Height, Scale);
    else
    {
        Bridge.SpatialMenuDistance = Distance;
        Bridge.SpatialMenuHeight = Height;
        Bridge.SpatialMenuScale = Scale;
        Bridge.SavePreferences();
    }
}

function string WristTileLabel()
{
    if (bWristPreviewPending)
        return "WATCH: LOOKING " $ (Bridge.WorldInfo != None
            ? int(FMax(0.0, WristPreviewUntil - Bridge.WorldInfo.RealTimeSeconds)) : 0) $ "s";
    if (bWristPreviewDone)
    {
        if (WristPreviewSeenMask == 3) return "WATCH: SEEN ON BOTH WRISTS";
        if (WristPreviewSeenMask == 1) return "WATCH: SEEN ON LEFT WRIST";
        if (WristPreviewSeenMask == 2) return "WATCH: SEEN ON RIGHT WRIST";
        return "WATCH: NOT SEEN, TRY AGAIN";
    }
    if (IsWristInspecting(0) || IsWristInspecting(1)) return "WATCH: SHOWING";
    return "TEST THE WATCH";
}

// The baseline tiles only raise NativeRecenterRequested; the controller tick
// performs the capture and it refuses an untracked head, so refuse here too
// rather than silently dropping the request.
function bool RequestBaselineCapture(bool bSeated, bool bRecenterOnly)
{
    if (Bridge == None) return false;
    CancelBaselineCapture();
    if (Bridge.NativeHeadTracked == 0 || Bridge.WorldInfo == None)
    {
        if (Bridge.PC != None)
            Bridge.PC.ClientMessage("Headset lost tracking: height unchanged. Try again.");
        return false;
    }
    Bridge.NativeRecenterRequested = 1;
    if (!bRecenterOnly)
    {
        bCaptureSeatedPosture = bSeated;
        bCapturePreviousSeatedPlay = Bridge.bSeatedPlay;
        // Before the recenter lands, so the new reference is floor-matched
        // (standing) or fixed-eye (seated) from its first frame.
        Bridge.bSeatedPlay = bSeated;
        Bridge.RefreshEyeBase();
        Bridge.NativeRecenterRequested = BASELINE_CAPTURE_REQUEST;
        PendingCaptureEpoch = Bridge.NativeCalibrationEpoch;
        PendingCaptureUntil = Bridge.WorldInfo.RealTimeSeconds + 3.0;
    }
    if (Bridge.PC != None)
        Bridge.PC.ClientMessage(bRecenterOnly ? "Recentering." :
            ("Calibrating " $ (bSeated ? "seated" : "standing") $ " height: hold still as you play."));
    return true;
}

function FinishBaselineCapture(bool bSucceeded)
{
    PendingCaptureUntil = 0.0;
    if (Bridge == None) return;
    if (Bridge.NativeRecenterRequested == BASELINE_CAPTURE_REQUEST)
        Bridge.NativeRecenterRequested = 0;
    Bridge.bSeatedPlay = bSucceeded ? bCaptureSeatedPosture : bCapturePreviousSeatedPlay;
    Bridge.RefreshEyeBase();
    Bridge.SavePreferences();
}

// Context loss and replacement requests settle a capture already accepted by
// native before rolling back an unaccepted one. No WorldInfo is needed here.
function CancelBaselineCapture()
{
    if (PendingCaptureUntil <= 0.0) return;
    FinishBaselineCapture(Bridge != None && Bridge.NativeCalibrationEpoch != PendingCaptureEpoch);
}

// Confirms from the real native numbers, not from the fact a button was pressed.
function UpdateBaselineCapture()
{
    if (PendingCaptureUntil <= 0.0) return;
    if (Bridge == None) { CancelBaselineCapture(); return; }
    if (Bridge.NativeCalibrationEpoch != PendingCaptureEpoch)
    {
        FinishBaselineCapture(true);
        if (Bridge.PC != None)
            Bridge.PC.ClientMessage((bCaptureSeatedPosture ? "Seated" : "Standing") $ " height set: "
                $ int(Bridge.NativeStandingHeight * 100) $ " cm.");
        return;
    }
    if (Bridge.NativeRecenterRequested != BASELINE_CAPTURE_REQUEST || Bridge.WorldInfo == None)
    {
        CancelBaselineCapture();
        return;
    }
    if (Bridge.WorldInfo.RealTimeSeconds >= PendingCaptureUntil)
    {
        FinishBaselineCapture(false);
        if (Bridge.PC != None)
            Bridge.PC.ClientMessage("Headset lost tracking: height unchanged. Try again.");
    }
}

// Reset to the authored active profile, not a saved custom calibration.
function ApplyProfileDefaultFit()
{
    if (Bridge == None) return;
    if (!Bridge.ApplyActiveProfileDefaultFit()) return;
    SyncAimDegrees();
}

function string Subtitle(VRHandSelector S, int H, int Row)
{
    if (S.MenuPage == 11)
    {
        if (Row <= 2) return H == 0 ? "NUDGE -1 CM" : "NUDGE +1 CM";
        if (Row == 3) return "BOTH HANDS / SAVED FIT";
        if (Row == 4) return "ORIGINAL POUCH POSITION";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 10)
    {
        if (Row == 0) return "UNRANKED / NO XP";
        if (Row == 1) return "ZED TYPE";
        if (Row == 2) return "SPAWN 1-6 / UP TO 12 AT ONCE";
        if (Row == 3) return "BOSSES: ONE PER PRESS";
        if (Row == 4) return "MONEY REFILLS THIS SESSION";
        return H == 0 ? "VR-READY WEAPONS" : "CLEAR ALL / RESET";
    }
    if (S.MenuPage == 9)
    {
        if (Row == 0) return H == 0 ? "LOWER 1 CM" : "RAISE 1 CM";
        if (Row == 1) return H == 0 ? "DEFAULT HEIGHT" : "SIT AS YOU PLAY";
        if (Row == 2) return H == 0 ? "STAND AS YOU PLAY" : "FACE FORWARD";
        if (Row == 3) return "SEATED MODE";
        if (Row == 4) return "YOUR MEASURED HEIGHT";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 8)
    {
        if (Row <= 2) return H == 0 ? "NUDGE -0.5 CM" : "NUDGE +0.5 CM";
        if (Row == 3) return H == 0 ? "HEADSET DEFAULT" : "SHOW HAND ALIGNMENT";
        if (Row == 4) return "HAND POSITION ON GRIP (CM)";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 7 || S.MenuPage == 12)
    {
        if (Row <= 4) return H == 0 ? "DECREASE (-)" : "INCREASE (+)";
        if (Row == 3) return H == 0 ? "RESET FIT ONLY" : "POSITION / ROTATION";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 6)
    {
        if (Row == 0) return "VISIBILITY";
        if (Row <= 3) return H == 0 ? "DECREASE (-)" : "INCREASE (+)";
        if (Row == 4) return H == 0 ? "RESET DEFAULT" : "PAGE NAVIGATION";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 1)
    {
        if (Row <= 2) return H == 0 ? "DECREASE (-)" : "INCREASE (+)";
        if (Row == 3) return H == 0 ? "HEADSET DEFAULT" : "HEIGHT, HANDS, POUCH, WATCH";
        if (Row == 4) return H == 0 ? "TARGET RANGE" : "MENU POSITION";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 2)
    {
        if (Row == 0) return "STAND OR SIT AS YOU PLAY";
        if (Row == 1) return H == 0 ? "FACE FORWARD" : "SEATED HEIGHT";
        if (Row == 2) return H == 0 ? "CROUCHED " $ int((Bridge.NativeStandingHeight - Bridge.NativeHeadHeight)*100)
            $ " OF " $ int(Bridge.NativeStandingHeight * 100) $ " CM" : "SHOW HAND ALIGNMENT";
        if (Row == 3) return H == 0 ? "AMMO REACH" : "SIZES AND LINKED POUCHES";
        if (Row == 4) return H == 0 ? "HOLD THE HAND AT YOUR CHEST" : "WRISTWATCH";
        return H == 0 ? "CLOSE" : "NAVIGATION";
    }
    if (S.MenuPage == 3)
    {
        if (Row <= 2) return H == 0 ? "DECREASE (-)" : "INCREASE (+)";
        if (Row == 3) return "RECENTER";
        if (Row == 4) return H == 0 ? "RESET DEFAULT" : "PAGE NAVIGATION";
        return H == 0 ? "CLOSE (AUTO-SAVED)" : "NAVIGATION";
    }
    if (S.MenuPage == 4)
    {
        if (Row == 0) return "TARGET SPAWN";
        if (Row == 1) return "FRIENDLY PATIENT";
        if (Row == 2) return H == 0 ? "TARGETS + PATIENT" : "TARGETS";
        if (Row == 3) return H == 0 ? "WEAPONS" : "AMMUNITION";
        if (Row == 4) return H == 0 ? "CALIBRATION" : "RESUME WAVES";
        return H == 0 ? "TAKING DAMAGE" : "EQUIPMENT";
    }
    if (S.MenuPage == 5)
    {
        // With no profiles the cycle and destination rows fall back to CLOSE /
        // BACK TO PRACTICE labels, so their subtitles must say that too.
        if (GetArmoryProfileCount() <= 0)
        {
            if (Row == 1) return "ARMORY EMPTY";
            if (Row == 3) return "AMMUNITION";
            if (Row == 4) return "INVENTORY";
            return H == 0 ? "CLOSE" : "NAVIGATION";
        }
        if (Row == 0) return H == 0 ? "CYCLE PREVIOUS" : "CYCLE NEXT";
        if (Row == 1) return "SELECTED WEAPON";
        if (Row == 2) return H == 0 ? "DESTINATION: LEFT" : "DESTINATION: RIGHT";
        if (Row == 3) return "AMMUNITION";
        if (Row == 4) return "INVENTORY";
        return H == 0 ? "CLOSE" : "NAVIGATION";
    }
    return H == 0 ? "LEFT" : "RIGHT";
}

function string Tenths(float Value)
{
    local int Scaled;
    Scaled = int(Abs(Value) * 10 + 0.5);
    return ((Value < 0 && Scaled > 0) ? "-" : "") $ (Scaled / 10) $ "." $ (Scaled % 10);
}

function string Label(VRHandSelector S, int H, int Row)
{
    local string Sign;
    local vector Offset;
    local name WeaponName;
    local int N, Index;
    local KFInventoryManager Inv;
    local Inventory Item;
    local KFWeapon W;

    Sign = H == 0 ? " - " : " + ";
    if (S.MenuPage == 10)
    {
        switch (Row)
        {
        case 0: return H == 0 ? (SandboxActive() ? "END SANDBOX" : "START (NO XP)") : "CLOSE PANEL";
        case 1: return (H == 0 ? "< " : "> ") $ Mid(class'VRPracticeRange'.static.SandboxZedName(SandboxZedIndex), 7);
        case 2: return (H == 0 ? "COUNT - " : "COUNT + ") $ Max(1, SandboxCount);
        case 3: return H == 0 ? "SPAWN IDLE ZEDS" : "SPAWN ATTACKERS";
        case 4: return H == 0 ? "REFILL MONEY" : "OPEN TRADER";
        default: return H == 0 ? "VR ARMORY" : "CLEAR TARGETS";
        }
    }
    if (S.MenuPage == 1)
    {
        switch (Row)
        {
        case 0: return "PITCH" $ Sign $ int(Bridge.FirearmAimPitchDegrees);
        case 1: return "YAW" $ Sign $ int(Bridge.FirearmAimYawDegrees);
        case 2: return "ROLL" $ Sign $ int(Bridge.FirearmAimRollDegrees);
        case 3: return H == 0 ? "RESET GUN FIT" : "MORE CALIBRATION";
        case 4: return H == 0 ? ("TARGET AT " $ int((DownrangeTargetDistance <= 0.0 ? 500.0 : DownrangeTargetDistance) * 0.02) $ "m") : "MENU POSITION";
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 2)
    {
        switch (Row)
        {
        case 0: return H == 0 ? "CALIBRATE STANDING" : "CALIBRATE SEATED";
        case 1: return H == 0 ? "RECENTER" : "SEATED HEIGHT";
        case 2: return H == 0 ? "CALIBRATE HANDS" : (Bridge.bAlignmentMarkers ? "ALIGNMENT: ON" : "ALIGNMENT: OFF");
        case 3: return H == 0 ? "CALIBRATE POUCH" : "POUCH AND GRENADE ZONES";
        case 4: return H == 0 ? "GRENADE ZONE HERE" : WristTileLabel();
        default: return H == 0 ? "CLOSE" : "CALIBRATE GUN";
        }
    }
    if (S.MenuPage == 13)
    {
        switch (Row)
        {
            case 0: return "GRENADE ZONE HERE";
            case 1: return "LINKED POUCHES HERE";
            case 2: return "GRENADE SIZE" $ Sign $ int(Bridge.GrenadeZoneScale * 100) $ "%";
            case 3: return "POUCH SIZE" $ Sign $ int(Bridge.AmmoPouchScale * 100) $ "%";
            case 4: return H == 0 ? "RESET GRENADE ZONE" : "RESET POUCHES";
            default: return H == 0 ? "CLOSE" : "POUCH FINE TUNING";
        }
    }
    if (S.MenuPage == 11)
    {
        switch (Row)
        {
        case 0: return (H == 0 ? "BACK " : "FORWARD ") $ int(Bridge.AmmoPouchAdjustment.X) $ "cm";
        case 1: return (H == 0 ? "NARROWER " : "WIDER ") $ int(Bridge.AmmoPouchAdjustment.Y) $ "cm";
        case 2: return (H == 0 ? "LOWER " : "RAISE ") $ int(Bridge.AmmoPouchAdjustment.Z) $ "cm";
        case 3: return "ZONE SIZE" $ Sign $ int(Bridge.AmmoPouchScale * 100) $ "%";
        case 4: return H == 0 ? "RESET POUCH FIT" : "PLACE POUCH HERE";
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 9)
    {
        switch (Row)
        {
        case 0: return (H == 0 ? "LOWER " : "RAISE ") $ int(Bridge.SeatedEyeOffset) $ "cm";
        case 1: return H == 0 ? "RESET HEIGHT" : "CALIBRATE SEATED";
        case 2: return H == 0 ? "CALIBRATE STANDING" : "RECENTER";
        case 3: return "MODE: " $ (Bridge.bSeatedPlay ? "SEATED" : "STANDING");
        case 4: return "BASE " $ int(Bridge.NativeStandingHeight * 100) $ "cm";
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 3)
    {
        switch (Row)
        {
        case 0: return "DISTANCE" $ Sign $ PlacementValue('Distance') @ "m";
        case 1: return "HEIGHT" $ Sign $ PlacementValue('Height') @ "m";
        case 2: return "SCALE" $ Sign $ PlacementValue('Scale');
        case 3: return "RECENTER";
        case 4: return H == 0 ? "RESET MENU POSITION" : "AMMO COUNTER";
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 8)
    {
        Offset = Bridge.CurrentWristOffset();
        switch (Row)
        {
        case 0: return (H == 0 ? "BACK " : "FORWARD ") $ Tenths(Offset.X);
        case 1: return (H == 0 ? "INWARD " : "OUTWARD ") $ Tenths(Offset.Y);
        case 2: return (H == 0 ? "DOWN " : "UP ") $ Tenths(Offset.Z);
        case 3: return H == 0 ? "RESET HAND FIT" : (Bridge.bAlignmentMarkers ? "ALIGN MARKERS: ON" : "ALIGN MARKERS: OFF");
        case 4: return Tenths(Offset.X) $ " " $ Tenths(Offset.Y) $ " " $ Tenths(Offset.Z);
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 6)
    {
        switch (Row)
        {
        case 0: return Bridge.bWeaponAmmoReadouts ? "AMMO COUNTER: ON" : "AMMO COUNTER: OFF";
        case 1: return "SCALE " $ int(FClamp(Bridge.WeaponAmmoReadoutScale, 0.5, 2.0) * 100.0 + 0.5) $ "%";
        case 2: return "FORWARD " $ int(FClamp(Bridge.WeaponAmmoReadoutForward, -12.0, 12.0));
        case 3: return "HEIGHT " $ int(FClamp(Bridge.WeaponAmmoReadoutHeight, -12.0, 12.0));
        case 4: return H == 0 ? "RESET AMMO COUNTER" : "CALIBRATE WATCH";
        default: return H == 0 ? "CLOSE (AUTO-SAVED)" : "BACK (AUTO-SAVED)";
        }
    }
    if (S.MenuPage == 7 || S.MenuPage == 12)
    {
        switch (Row)
        {
        case 0: return (S.MenuPage == 7 ? "FORWARD" $ Sign $ Tenths(Bridge.WristwatchOffset.X) : "PITCH" $ Sign $ int(Bridge.WristwatchRotation.Pitch * UnrRotToDeg));
        case 1: return (S.MenuPage == 7 ? "SIDE" $ Sign $ Tenths(Bridge.WristwatchOffset.Y) : "YAW" $ Sign $ int(Bridge.WristwatchRotation.Yaw * UnrRotToDeg));
        case 2: return (S.MenuPage == 7 ? "HEIGHT" $ Sign $ Tenths(Bridge.WristwatchOffset.Z) : "ROLL" $ Sign $ int(Bridge.WristwatchRotation.Roll * UnrRotToDeg));
        case 3: return H == 0 ? "RESET WATCH FIT" : (S.MenuPage == 7 ? "ROTATION" : "POSITION");
        case 4: return "SIZE" $ Sign $ int(Bridge.WristwatchScale * 100) $ "%";
        default: return H == 0 ? "CLOSE" : "BACK TO AMMO COUNTER";
        }
    }

    if (S.MenuPage == 4)
    {
        switch (Row)
        {
        case 0: return H == 0 ? "SPAWN DUMMY" : "SPAWN MIXED HORDE";
        case 1: return H == 0 ? "HEALING PATIENT" : "RESET PATIENT";
        // The left tile really calls ClearTargets(), which also removes the
        // patient (VRPracticeRange.ClearTargets -> ClearPatient), so "CLEAR
        // TARGETS" under-reported what the button does.
        case 2: return H == 0 ? "CLEAR ALL" : "RESET RANGE";
        case 3: return H == 0 ? "ARMORY" : "REFILL AMMO";
        case 4: return H == 0 ? "CALIBRATION" : "END PRACTICE";
        // Says what the tile does for guard and parry work, not what the
        // underlying cheat is called.
        default: return H == 0 ? (PracticeInvulnerable() ? "TAKING DAMAGE: NO" : "TAKING DAMAGE: YES") : "WEAPON SELECTOR";
        }
    }
    if (S.MenuPage == 5)
    {
        N = GetArmoryProfileCount();
        if (N <= 0)
        {
            switch (Row)
            {
            case 1: return "NO WEAPONS";
            case 3: return "REFILL AMMO";
            case 4: return "WEAPON SELECTOR";
            default: return H == 0 ? "CLOSE" : (SandboxActive() ? "BACK TO SANDBOX" : "BACK TO PRACTICE");
            }
        }
        Index = ((S.ArmoryIndex % N) + N) % N;
        WeaponName = Bridge.WeaponProfiles[Index].WeaponClassName;
        switch (Row)
        {
        case 0: return H == 0 ? "PREVIOUS WEAPON" : "NEXT WEAPON";
        case 1:
            Inv = KFInventoryManager(Bridge.Human.InvManager);
            W = None;
            if (Inv != None)
            {
                for (Item = Inv.InventoryChain; Item != None; Item = Item.Inventory)
                    if (Item.Class.Name == WeaponName && KFWeapon(Item) != None) { W = KFWeapon(Item); break; }
            }
            if (W != None) return W.GetHumanReadableName() @ (PendingWeapon == W ? "[LOADING]" : "[OWNED]");
            return string(WeaponName);
        case 2:
            if (Bridge.NetworkPracticeAvailable() && !SandboxActive()) return H == 0 ? "EQUIP OWNED LEFT" : "EQUIP OWNED RIGHT";
            return H == 0 ? "ADD / EQUIP LEFT" : "ADD / EQUIP RIGHT";
        case 3: return "REFILL AMMO";
        case 4: return "WEAPON SELECTOR";
        default: return H == 0 ? "CLOSE" : (SandboxActive() ? "BACK TO SANDBOX" : "BACK TO PRACTICE");
        }
    }
    return "BACK";
}

function SyncAimDegrees()
{
    local int N;
    if (Bridge != None) Bridge.SavePreferences();
    if (Bridge == None || Bridge.HandInventory == None || Bridge.HandInventory.Registry == None) return;
    for (N = 0; N < Bridge.HandInventory.Registry.Items.Length; ++N)
        if (Bridge.HandInventory.Registry.Items[N].Presenter != None)
        {
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimPitchDegrees = Bridge.FirearmAimPitchDegrees;
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimYawDegrees = Bridge.FirearmAimYawDegrees;
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimRollDegrees = Bridge.FirearmAimRollDegrees;
        }
}

function DisarmTriggers()
{
    if (Bridge != None)
    {
        Bridge.Hands[0].bTriggerArmed = false;
        Bridge.Hands[1].bTriggerArmed = false;
    }
}

function bool Activate(VRHandSelector S, int H, int Row)
{
    local float Step;
    local VRPracticeRange Range;
    local class<KFWeapon> WeaponClass;
    local KFWeapon W;
    local KFInventoryManager Inv;
    local Inventory Item;
    local name TargetName;
    local int N, Index, DisplayHand;
    local VRChestGrenade Grenade;
    local VRDualHandInput Input;

    Step = H == 0 ? -1 : 1;
    if (S.MenuPage == 13)
    {
        if (Row == 0 && Bridge.HandInventory != None && Bridge.HandInventory.Input != None)
        {
            Grenade = Bridge.HandInventory.Input.Grenade;
            if (Grenade != None && Grenade.HandTracked(S.Hand))
            {
                Bridge.ChestGrenadeOffset = (Grenade.GrabPoint(S.Hand) - Grenade.ChestOrigin()) << Grenade.Torso;
                Bridge.bChestGrenadeCentered = true;
            }
        }
        if (Row == 1) PlacePouchAtHand(S.Hand);
        if (Row == 2) Bridge.GrenadeZoneScale = FClamp(Bridge.GrenadeZoneScale + Step * 0.05, 0.5, 1.5);
        if (Row == 3) Bridge.AmmoPouchScale = FClamp(Bridge.AmmoPouchScale + Step * 0.05, 0.5, 1.5);
        if (Row == 4 && H == 0) { Bridge.ChestGrenadeOffset = vect(10.5,9.5,6.0); Bridge.bChestGrenadeCentered = true; Bridge.GrenadeZoneScale = 1; }
        if (Row == 4 && H == 1) { Bridge.AmmoPouchAdjustment = vect(0,0,0); Bridge.AmmoPouchScale = 1; }
        if (Row <= 4) { Bridge.SavePreferences(); return false; }
        if (H == 1) { S.MenuPage = 11; return false; }
        DisarmTriggers(); S.MenuPage = 0; S.bUtilities = false; return true;
    }
    if (S.MenuPage == 11)
    {
        if (Row == 0) Bridge.AmmoPouchAdjustment.X = FClamp(Bridge.AmmoPouchAdjustment.X + Step, -15, 20);
        if (Row == 1) Bridge.AmmoPouchAdjustment.Y = FClamp(Bridge.AmmoPouchAdjustment.Y + Step, -3, 25);
        if (Row == 2) Bridge.AmmoPouchAdjustment.Z = FClamp(Bridge.AmmoPouchAdjustment.Z + Step, -20, 20);
        if (Row == 3) Bridge.AmmoPouchScale = FClamp(Bridge.AmmoPouchScale + Step * 0.05, 0.5, 1.5);
        if (Row == 4 && H == 0) { Bridge.AmmoPouchAdjustment = vect(0,0,0); Bridge.AmmoPouchScale = 1; }
        if (Row == 4 && H == 1) PlacePouchAtHand(S.Hand);
        if (Row <= 2 || Row == 4)
        {
            Bridge.SavePreferences();
            if (S.Display != None) S.Display.bNeedsUpdate = true;
            Input = Bridge.HandInventory != None ? Bridge.HandInventory.Input : None;
            if (Input != None)
                for (DisplayHand = 0; DisplayHand < 2; ++DisplayHand)
                    if (Input.Selectors[DisplayHand] != None && Input.Selectors[DisplayHand].MenuPage == 11
                        && Input.Selectors[DisplayHand].Display != None)
                        Input.Selectors[DisplayHand].Display.bNeedsUpdate = true;
        }
        if (Row == 5)
        {
            DisarmTriggers();
            if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
            S.MenuPage = 2;
        }
        return false;
    }
    if (S.MenuPage == 10)
    {
        if (Row == 0)
        {
            if (H == 1) { S.MenuPage = 0; S.bUtilities = false; return true; }
            SandboxCommand(SandboxActive() ? "off" : "sandbox"); return false;
        }
        if (Row == 1)
        {
            N = class'VRPracticeRange'.static.SandboxZedCount();
            if (N > 0) SandboxZedIndex = (SandboxZedIndex + int(Step) + N) % N;
            return false;
        }
        if (Row == 2) { SandboxCount = Clamp(Max(1, SandboxCount) + int(Step), 1, 6); return false; }
        if (!SandboxActive()) { Bridge.PC.ClientMessage("Start the UNRANKED / NO XP sandbox first."); return false; }
        if (Row == 3) SandboxCommand((H == 0 ? "passive " : "zed ") $ SandboxZedIndex $ " " $ Max(1, SandboxCount));
        if (Row == 4)
        {
            SandboxCommand(H == 0 ? "money" : "trader");
            if (H == 1) { S.MenuPage = 0; S.bUtilities = false; return true; }
        }
        if (Row == 5 && H == 0) { S.MenuPage = 5; return false; }
        if (Row == 5 && H == 1) SandboxCommand("clear");
        return false;
    }
    if (S.MenuPage == 1)
    {
        if (Row == 0) { Bridge.FirearmAimPitchDegrees = FClamp(Bridge.FirearmAimPitchDegrees + Step, -80, 80); SyncAimDegrees(); return false; }
        if (Row == 1) { Bridge.FirearmAimYawDegrees = FClamp(Bridge.FirearmAimYawDegrees + Step, -80, 80); SyncAimDegrees(); return false; }
        if (Row == 2) { Bridge.FirearmAimRollDegrees = FClamp(Bridge.FirearmAimRollDegrees + Step, -80, 80); SyncAimDegrees(); return false; }
        if (Row == 3 && H == 0) { ApplyProfileDefaultFit(); return false; }
        if (Row == 3 && H == 1) { S.MenuPage = 2; return false; }
        if (Row == 4 && H == 0)
        {
            if (DownrangeTargetDistance <= 250) DownrangeTargetDistance = 500;
            else if (DownrangeTargetDistance <= 500) DownrangeTargetDistance = 1000;
            else DownrangeTargetDistance = 250;
            return false;
        }
        if (Row == 4 && H == 1) { S.MenuPage = 3; return false; }
        if (Row == 5)
        {
            DisarmTriggers();
            if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
            if (Practice(true) != None) S.MenuPage = 4;
            else { S.MenuPage = 0; S.bUtilities = false; }
            return false;
        }
    }
    else if (S.MenuPage == 2)
    {
        // Both capture tiles share one baseline capture: the native path
        // resets HeadAim at the current physical pose and republishes
        // NativeStandingHeight from it (Adapter.cpp). They differ in the
        // posture held and in bSeatedPlay: standing in a STAGE space puts the
        // real floor on the pawn's floor, seated keeps the fixed pawn eye.
        if (Row == 0) { RequestBaselineCapture(H == 1, false); return false; }
        if (Row == 1)
        {
            if (H == 1) S.MenuPage = 9;
            else RequestBaselineCapture(false, true);
            return false;
        }
        if (Row == 2 && H == 0) { S.MenuPage = 8; Bridge.bAlignmentMarkers = true; return false; }
        if (Row == 2 && H == 1) { Bridge.bAlignmentMarkers = !Bridge.bAlignmentMarkers; return false; }
        if (Row == 3 && H == 0) { S.MenuPage = 11; return false; }
        if (Row == 3 && H == 1) { S.MenuPage = 13; return false; }
        if (Row == 4 && H == 0)
        {
            if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None && Bridge.HandInventory.Input.Grenade != None
                && Bridge.HandInventory.Input.Grenade.HandTracked(S.Hand))
            {
                Grenade = Bridge.HandInventory.Input.Grenade;
                Bridge.ChestGrenadeOffset = (Grenade.GrabPoint(S.Hand) - Grenade.ChestOrigin()) << Grenade.Torso;
                Bridge.bChestGrenadeCentered = true;
                Bridge.SavePreferences();
                Bridge.PC.ClientMessage("Grenade zone saved where your " $ (S.Hand == 0 ? "left" : "right") $ " hand is.");
            }
            else if (Bridge.PC != None) Bridge.PC.ClientMessage("Grenade zone unchanged: keep the hand in view of the headset and try again.");
            return false;
        }
        // Closing the selector is what makes the preview real: native
        // suppresses the wrist reveal for as long as a selector is captured.
        if (Row == 4 && H == 1) { StartWristPreview(S); return true; }
        if (Row == 5)
        {
            DisarmTriggers();
            if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
            S.MenuPage = 1;
            return false;
        }
    }
    else if (S.MenuPage == 9)
    {
        if (Row == 0)
        {
            if (!Bridge.bSeatedPlay)
            {
                if (Bridge.PC != None) Bridge.PC.ClientMessage("Calibrate seated first, then adjust the seated view height.");
                return false;
            }
            Bridge.SeatedEyeOffset = FClamp(Bridge.SeatedEyeOffset + Step, -40.0, 12.0);
            Bridge.RefreshEyeBase();
            Bridge.SavePreferences();
            return false;
        }
        if (Row == 1)
        {
            if (H == 1) RequestBaselineCapture(true, false);
            else { Bridge.SeatedEyeOffset = 0; Bridge.RefreshEyeBase(); Bridge.SavePreferences(); }
            return false;
        }
        if (Row == 2) { RequestBaselineCapture(false, H == 1); return false; }
        if (Row == 5)
        {
            DisarmTriggers();
            if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
            S.MenuPage = 2;
        }
        return false;
    }
    else if (S.MenuPage == 3)
    {
        if (Row <= 2) { EditPlacement(Row, Step); return false; }
        if (Row == 3) { Bridge.NativeRecenterRequested = 1; return false; }
        if (Row == 4)
        {
            if (H == 1) { S.MenuPage = 6; return false; }
            EditPlacement(0, 0, true);
            return false;
        }
        if (Row == 5)
        {
            DisarmTriggers();
            if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
            S.MenuPage = 1;
            return false;
        }
    }
    else
    {
        if (S.MenuPage == 6)
        {
            if (Row == 0) { Bridge.bWeaponAmmoReadouts = !Bridge.bWeaponAmmoReadouts; Bridge.SavePreferences(); return false; }
            if (Row == 1) { Bridge.WeaponAmmoReadoutScale = FClamp(Bridge.WeaponAmmoReadoutScale + Step*0.1, 0.5, 2.0); Bridge.SavePreferences(); return false; }
            if (Row == 2) { Bridge.WeaponAmmoReadoutForward = FClamp(Bridge.WeaponAmmoReadoutForward + Step, -12.0, 12.0); Bridge.SavePreferences(); return false; }
            if (Row == 3) { Bridge.WeaponAmmoReadoutHeight = FClamp(Bridge.WeaponAmmoReadoutHeight + Step, -12.0, 12.0); Bridge.SavePreferences(); return false; }
            if (Row == 4)
            {
                if (H == 1) { S.MenuPage = 7; return false; }
                Bridge.WeaponAmmoReadoutScale = 1.0;
                Bridge.WeaponAmmoReadoutForward = 0.0;
                Bridge.WeaponAmmoReadoutHeight = 0.0;
                Bridge.SavePreferences();
                return false;
            }
            if (Row == 5)
            {
                DisarmTriggers();
                if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
                S.MenuPage = 3;
            }
            return false;
        }
        if (S.MenuPage == 8)
        {
            // Nudges the saved adjustment on top of the profile's wrist offset,
            // in the right hand's aim frame; the left hand mirrors it.
            if (Row == 0) { Bridge.HandWristAdjust.X = FClamp(Bridge.HandWristAdjust.X + Step * 0.5, -10, 10); Bridge.SavePreferences(); return false; }
            if (Row == 1) { Bridge.HandWristAdjust.Y = FClamp(Bridge.HandWristAdjust.Y + Step * 0.5, -10, 10); Bridge.SavePreferences(); return false; }
            if (Row == 2) { Bridge.HandWristAdjust.Z = FClamp(Bridge.HandWristAdjust.Z + Step * 0.5, -10, 10); Bridge.SavePreferences(); return false; }
            if (Row == 3)
            {
                if (H == 1) { Bridge.bAlignmentMarkers = !Bridge.bAlignmentMarkers; return false; }
                Bridge.HandWristAdjust = vect(0,0,0);
                Bridge.SavePreferences();
                return false;
            }
            if (Row == 5)
            {
                DisarmTriggers();
                Bridge.bAlignmentMarkers = false;
                if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
                S.MenuPage = 2;
            }
            return false;
        }
        if (S.MenuPage == 7 || S.MenuPage == 12)
        {
            if (S.MenuPage == 7)
            {
                if (Row == 0) Bridge.WristwatchOffset.X = FClamp(Bridge.WristwatchOffset.X + Step * 0.5, -12, 12);
                if (Row == 1) Bridge.WristwatchOffset.Y = FClamp(Bridge.WristwatchOffset.Y + Step * 0.5, -12, 12);
                if (Row == 2) Bridge.WristwatchOffset.Z = FClamp(Bridge.WristwatchOffset.Z + Step * 0.5, -12, 12);
            }
            else
            {
                if (Row == 0) Bridge.WristwatchRotation.Pitch += int(Step * 5 * DegToUnrRot);
                if (Row == 1) Bridge.WristwatchRotation.Yaw += int(Step * 5 * DegToUnrRot);
                if (Row == 2) Bridge.WristwatchRotation.Roll += int(Step * 5 * DegToUnrRot);
                Bridge.WristwatchRotation = Normalize(Bridge.WristwatchRotation);
            }
            if (Row == 3)
            {
                if (H == 1) { S.MenuPage = S.MenuPage == 7 ? 12 : 7; return false; }
                Bridge.WristwatchOffset = vect(0,0,0); Bridge.WristwatchRotation = rot(0,0,0); Bridge.WristwatchScale = 1;
            }
            if (Row == 4) Bridge.WristwatchScale = FClamp(Bridge.WristwatchScale + Step * 0.05, 0.5, 2);
            if (Row <= 4) Bridge.SavePreferences();
            if (Row == 5)
            {
                DisarmTriggers();
                if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
                S.MenuPage = 6;
            }
            return false;
        }
        if (S.MenuPage < 4) return false;
        Range = Practice(true);
        if (Range == None && S.MenuPage == 4 && Bridge.NetworkPracticeAvailable())
            return ActivateNetworkPractice(S, H, Row);
        if (Range == None && !(S.MenuPage == 5 && Bridge.NetworkPracticeAvailable()))
        { S.MenuPage = 0; S.bUtilities = false; return false; }
        if (S.MenuPage == 4)
        {
            if (Row == 0) { if (H == 0) Range.SpawnTarget("ClotC", false); else Range.SpawnMixedHorde(); return false; }
            if (Row == 1) { Range.HandleCommand(H == 0 ? "patient" : "reset", Bridge.PC); return false; }
            // Reset range restores the starting set, patient included, so the
            // right tile really does return the range to its opening state.
            if (Row == 2) { Range.ClearTargets(); if (H == 1) { Range.SpawnDefaults(); Range.SpawnPatient(50); } return false; }
            if (Row == 3 && H == 0) { S.MenuPage = 5; return false; }
            if (Row == 3 && H == 1) { Range.Refill(); return false; }
            if (Row == 4 && H == 0) { S.MenuPage = 1; return false; }
            if (Row == 4 && H == 1) { Range.EndPractice("menu"); return true; }
            if (Row == 5 && H == 0) { Range.SetInvulnerable(!Range.IsInvulnerable()); return false; }
            if (Row == 5 && H == 1) { S.MenuPage = 0; S.bUtilities = false; return false; }
        }
        else if (S.MenuPage == 5)
        {
            N = GetArmoryProfileCount();
            // With no profiles, rows 0 and 2 are labelled CLOSE / BACK TO
            // PRACTICE, so they must close and go back rather than sit inert.
            if (N <= 0 && (Row == 0 || Row == 2))
            {
                DisarmTriggers();
                if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
                S.MenuPage = SandboxActive() ? 10 : 4;
                return false;
            }
            if (N > 0 && Row == 0)
            {
                S.ArmoryIndex = ((S.ArmoryIndex + int(Step)) % N + N) % N;
                return false;
            }
            if (N > 0 && Row == 2)
            {
                if (Bridge.Human == None || Bridge.Human.InvManager == None) return false;
                Inv = KFInventoryManager(Bridge.Human.InvManager);
                Index = ((S.ArmoryIndex % N) + N) % N;
                TargetName = Bridge.WeaponProfiles[Index].WeaponClassName;
                W = None;
                for (Item = Inv.InventoryChain; Item != None; Item = Item.Inventory)
                {
                    if (Item.Class.Name == TargetName && KFWeapon(Item) != None)
                    {
                        W = KFWeapon(Item);
                        break;
                    }
                }
                if (W == None && SandboxActive())
                {
                    // Both local and network sandbox grants share the tracked
                    // authority path; local grants must also be removed on exit.
                    if (PendingSandboxWeapon != '') return false;
                    PendingSandboxWeapon = TargetName;
                    PendingSandboxPawn = Bridge.Human;
                    PendingHand = H;
                    PendingSandboxUntil = Bridge.WorldInfo.RealTimeSeconds + 8;
                    SandboxCommand("weapon " $ string(TargetName));
                    return false;
                }
                if (W == None && Bridge.NetworkPracticeAvailable())
                {
                    Bridge.PC.ClientMessage("Online you can only equip weapons you own. Buy or pick this one up first.");
                    return false;
                }
                if (W == None)
                {
                    WeaponClass = class<KFWeapon>(DynamicLoadObject("KFGameContent." $ TargetName, class'Class', true));
                    if (WeaponClass == None) WeaponClass = class<KFWeapon>(DynamicLoadObject("KF2VR." $ TargetName, class'Class', true));
                    if (WeaponClass == None) WeaponClass = class<KFWeapon>(DynamicLoadObject("KFGame." $ TargetName, class'Class', true));
                    if (WeaponClass != None)
                    {
                        Inv.MaxCarryBlocks = Max(Inv.MaxCarryBlocks, Inv.CurrentCarryBlocks + WeaponClass.static.GetDefaultModifiedWeightValue(0));
                        W = KFWeapon(Inv.CreateInventory(WeaponClass, true));
                        if (W != None) W.bGivenAtStart = true;
                    }
                }
                if (W != None)
                {
                    W.Class.static.TriggerAsyncContentLoad(W.Class);
                    if (Bridge.HandInventory != None && Bridge.HandInventory.CanDraw(W))
                    {
                        Bridge.HandInventory.Draw(H, W);
                        Bridge.Hands[H].bTriggerArmed = false;
                        if (Bridge.HandInventory.Input != None)
                        {
                            Bridge.HandInventory.Input.RefreshWeapon(H);
                            Bridge.HandInventory.PlaceAll();
                        }
                        PendingWeapon = None;
                    }
                    else
                    {
                        PendingWeapon = W;
                        PendingHand = H;
                        PendingUntil = Bridge.WorldInfo.RealTimeSeconds + 5.0;
                    }
                }
                else if (Bridge.PC != None) Bridge.PC.ClientMessage("Practice weapon unavailable: " $ TargetName);
                return false;
            }
            if (Row == 3)
            {
                if (Bridge.NetworkPracticeAvailable()) Bridge.RequestNetworkPractice("refill");
                else if (Range != None) Range.Refill();
                return false;
            }
            if (Row == 4) { S.OpenSelection(); S.MenuPage = 0; S.bUtilities = false; return false; }
            if (Row == 5)
            {
                DisarmTriggers();
                if (H == 0) { S.MenuPage = 0; S.bUtilities = false; return true; }
                S.MenuPage = SandboxActive() ? 10 : 4;
                return false;
            }
        }
    }
    return false;
}

function Preview(VRHandSelector S)
{
    if (S == None || Bridge == None) return;

    if (S.MenuPage == 1)
        FitPreview(S);
    else if (S.MenuPage == class'VRHandSelector'.const.PlacePage)
        PlacementPreview(S);
    else if (S.MenuPage == 2)
    {
        CrouchPreview(S);
        WristPreview(S);
        ChestPreview(S);
        PouchFitPreview();
    }
    else if (S.MenuPage == 3)
        MenuPlacementPreview(S);
    else if (S.MenuPage == 11)
        PouchFitPreview();
    else if (S.MenuPage == 13)
    { ChestPreview(S); PouchFitPreview(); }
}

function bool WatchFitActive()
{
    local int H;
    if (Bridge == None || Bridge.HandInventory == None || Bridge.HandInventory.Input == None) return false;
    for (H = 0; H < 2; ++H)
        if (Bridge.HandInventory.Input.IsSelectorOpen(H) && Bridge.HandInventory.Input.Selectors[H] != None
            && (Bridge.HandInventory.Input.Selectors[H].MenuPage == 7 || Bridge.HandInventory.Input.Selectors[H].MenuPage == 12)) return true;
    return PlaceKind == 2;
}
function PlacePouchAtHand(int Hand)
{
    local vector Existing, Delta, Forward, Right;
    local rotator Torso;
    if (Hand < 0 || Hand > 1 || (Bridge.NativeValidMask & (1 << Hand)) == 0) return;
    Torso = Bridge.BodyYaw();
    Forward = vector(Torso); Right = Normal(vect(0,0,1) cross Forward);
    Existing = Bridge.AmmoPouchPosition(Hand, class'VRInteractiveReload'.default.BeltOffset);
    Delta = Bridge.PalmPosition(Hand) - Existing;
    Bridge.AmmoPouchAdjustment.X = FClamp(Bridge.AmmoPouchAdjustment.X + (Delta dot Forward), -15, 20);
    Bridge.AmmoPouchAdjustment.Y = FClamp(Bridge.AmmoPouchAdjustment.Y + (Hand == 0 ? -1 : 1) * (Delta dot Right), -3, 25);
    Bridge.AmmoPouchAdjustment.Z = FClamp(Bridge.AmmoPouchAdjustment.Z + Delta.Z, -20, 20);
}

function PouchFitPreview()
{
    local int H;
    local vector Center;
    // The same anchor feeds ammunition, its readout and acquisition. Show
    // both mirrored centres while adjusting; this does not change grab radii.
    for (H = 0; H < 2; ++H)
    {
        Center = Bridge.AmmoPouchPosition(H, class'VRInteractiveReload'.default.BeltOffset);
        Bridge.DrawDebugSphere(Center, class'VRInteractiveReload'.default.BeltRadius * FClamp(Bridge.AmmoPouchScale, 0.5, 1.5), 32, 60, 220, 255, false);
    }
}

function FitPreview(VRHandSelector S)
{
    local vector Target, AimStart, AimDir, HitLoc, HitNorm;
    local int H;
    local Actor HitActor;
    local VRWeaponRuntime R;

    if (DownrangeTargetDistance <= 0) DownrangeTargetDistance = 500.0;

    Target = Bridge.HeadPosition + S.AxisForward * DownrangeTargetDistance;

    Bridge.DrawDebugLine(Target - S.AxisRight * 25.0, Target + S.AxisRight * 25.0, 255, 255, 255, false);
    Bridge.DrawDebugLine(Target - S.AxisUp * 25.0, Target + S.AxisUp * 25.0, 255, 255, 255, false);

    Bridge.DrawDebugBox(Target, vect(1, 8, 8), 255, 50, 50, false);
    Bridge.DrawDebugBox(Target, vect(1, 16, 16), 255, 255, 255, false);
    Bridge.DrawDebugBox(Target, vect(1, 24, 24), 50, 150, 255, false);

    for (H = 0; H < 2; ++H)
    {
        // The held gun's laser from its muzzle, along the shot direction, so
        // every fit change shows on the target at once.
        R = (Bridge.HandInventory != None && Bridge.HandInventory.Registry != None)
            ? Bridge.HandInventory.Registry.GetPrimary(H) : None;
        if (R != None && R.Presenter != None && R.Presenter.NativeWeaponReady != 0)
        {
            AimStart = R.Presenter.FireLocation;
            AimDir = vector(R.Presenter.FireRotation);
            Bridge.DrawDebugLine(AimStart, AimStart + AimDir * (DownrangeTargetDistance + 200), 255, 40, 40, false);
            HitActor = Bridge.Trace(HitLoc, HitNorm, AimStart + AimDir * (DownrangeTargetDistance + 200), AimStart, false);
            if (HitActor != None) Bridge.DrawDebugBox(HitLoc, vect(2, 2, 2), 255, 40, 40, false);
            if (FitGrabHand >= 0 && FitGunHand == H)
                Bridge.DrawDebugLine(Bridge.Hands[H].Position, Bridge.Hands[FitGrabHand].Position, 0, 255, 128, false);
        }
        else if (Bridge.Hands[H].Item != None)
        {
            AimStart = Bridge.Hands[H].Position;
            AimDir = vector(Bridge.Hands[H].AimRotation);
            Bridge.DrawDebugLine(AimStart, AimStart + AimDir * DownrangeTargetDistance, 0, 255, 128, false);

            HitActor = Bridge.Trace(HitLoc, HitNorm, AimStart + AimDir * (DownrangeTargetDistance + 100), AimStart, false);
            if (HitActor != None)
                Bridge.DrawDebugBox(HitLoc, vect(1.5, 1.5, 1.5), 255, 50, 50, false);
        }
    }
}

function CrouchPreview(VRHandSelector S)
{
    local vector Center, BaselinePoint, EnterPoint, ExitPoint, HeadPoint;
    local float Drop;

    Center = Bridge.HeadPosition + S.AxisForward * 100.0;
    Center.Z = Bridge.HeadPosition.Z;

    Drop = Bridge.NativeStandingHeight - Bridge.NativeHeadHeight;

    BaselinePoint = Center;
    BaselinePoint.Z = Bridge.HeadPosition.Z + (Drop * 50.0);
    Bridge.DrawDebugLine(BaselinePoint - S.AxisRight * 15.0, BaselinePoint + S.AxisRight * 15.0, 0, 255, 0, false);

    EnterPoint = BaselinePoint - vect(0,0,1) * (0.33 * 50.0);
    Bridge.DrawDebugLine(EnterPoint - S.AxisRight * 12.0, EnterPoint + S.AxisRight * 12.0, 0, 220, 255, false);

    ExitPoint = BaselinePoint - vect(0,0,1) * (0.22 * 50.0);
    Bridge.DrawDebugLine(ExitPoint - S.AxisRight * 12.0, ExitPoint + S.AxisRight * 12.0, 255, 220, 0, false);

    HeadPoint = Center;
    if (Bridge.Human != None && Bridge.Human.bIsCrouched)
        Bridge.DrawDebugBox(HeadPoint, vect(3, 10, 1), 0, 255, 255, false);
    else if (Drop >= 0.22)
        Bridge.DrawDebugBox(HeadPoint, vect(3, 10, 1), 255, 220, 0, false);
    else
        Bridge.DrawDebugBox(HeadPoint, vect(3, 10, 1), 255, 255, 255, false);
}

function WristPreview(VRHandSelector S)
{
    local int H;
    local vector HandPos, PanelCenter, Right;

    for (H = 0; H < 2; ++H)
    {
        HandPos = H == 0 ? Bridge.LeftPosition : Bridge.RightPosition;
        Right = H == 0 ? -S.AxisRight : S.AxisRight;
        PanelCenter = HandPos + S.AxisUp * 6.0 + Right * 4.0;

        if (IsWristInspecting(H))
        {
            Bridge.DrawDebugBox(PanelCenter, vect(2, 7, 5), 0, 255, 200, false);
            Bridge.DrawDebugLine(Bridge.HeadPosition, PanelCenter, 0, 255, 200, false);
        }
        else if (WristDwellTime[H] > 0)
        {
            Bridge.DrawDebugBox(PanelCenter, vect(2, 7, 5), 255, 220, 0, false);
            Bridge.DrawDebugLine(Bridge.HeadPosition, PanelCenter, 255, 220, 0, false);
        }
    }
}

function ChestPreview(VRHandSelector S)
{
    local vector ChestPos;
    if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None
        && Bridge.HandInventory.Input.Grenade != None)
    {
        ChestPos = Bridge.HandInventory.Input.Grenade.ChestGrabPosition();
        Bridge.DrawDebugSphere(ChestPos, Bridge.HandInventory.Input.Grenade.ChestGrabRadius(), 32, 255, 128, 0, false);
    }
}

function MenuPlacementPreview(VRHandSelector S)
{
    local vector MenuCenter;
    local float HalfWidth, HalfHeight;

    MenuCenter = Bridge.HeadPosition + S.AxisForward * (PlacementValue('Distance') * 50.0)
        + vect(0,0,1) * (PlacementValue('Height') * 50.0);

    HalfWidth = 43.30127 * PlacementValue('Scale');
    HalfHeight = HalfWidth * 9.0 / 16.0;

    Bridge.DrawDebugBox(MenuCenter, vect(1, 1, 1) * 2.0, 255, 255, 0, false);
    Bridge.DrawDebugLine(MenuCenter + S.AxisRight * HalfWidth + S.AxisUp * HalfHeight,
                         MenuCenter - S.AxisRight * HalfWidth + S.AxisUp * HalfHeight, 0, 255, 255, false);
    Bridge.DrawDebugLine(MenuCenter - S.AxisRight * HalfWidth + S.AxisUp * HalfHeight,
                         MenuCenter - S.AxisRight * HalfWidth - S.AxisUp * HalfHeight, 0, 255, 255, false);
    Bridge.DrawDebugLine(MenuCenter - S.AxisRight * HalfWidth - S.AxisUp * HalfHeight,
                         MenuCenter + S.AxisRight * HalfWidth - S.AxisUp * HalfHeight, 0, 255, 255, false);
    Bridge.DrawDebugLine(MenuCenter + S.AxisRight * HalfWidth - S.AxisUp * HalfHeight,
                         MenuCenter + S.AxisRight * HalfWidth + S.AxisUp * HalfHeight, 0, 255, 255, false);
}

// ---------------------------------------------------------------------------
// GUN FIT buttons and gesture (the square page in VRHandSelector).

function FitButton(int I)
{
    switch (I)
    {
    case 0: Bridge.FirearmAimPitchDegrees = FClamp(Bridge.FirearmAimPitchDegrees - 1, -80, 80); break;
    case 1: Bridge.FirearmAimPitchDegrees = FClamp(Bridge.FirearmAimPitchDegrees + 1, -80, 80); break;
    case 2: Bridge.FirearmAimYawDegrees = FClamp(Bridge.FirearmAimYawDegrees - 1, -80, 80); break;
    case 3: Bridge.FirearmAimYawDegrees = FClamp(Bridge.FirearmAimYawDegrees + 1, -80, 80); break;
    case 4: Bridge.FirearmAimRollDegrees = FClamp(Bridge.FirearmAimRollDegrees - 1, -80, 80); break;
    case 5: Bridge.FirearmAimRollDegrees = FClamp(Bridge.FirearmAimRollDegrees + 1, -80, 80); break;
    case 6: ApplyProfileDefaultFit(); return;
    case 7:
        if (DownrangeTargetDistance <= 250) DownrangeTargetDistance = 500;
        else if (DownrangeTargetDistance <= 500) DownrangeTargetDistance = 1000;
        else DownrangeTargetDistance = 250;
        return;
    default: return;
    }
    SyncAimDegrees();
}

// The aim offset to every presenter without writing the config (per frame
// while the gesture turns the gun); SyncAimDegrees saves.
function SyncAimLive()
{
    local int N;
    if (Bridge == None || Bridge.HandInventory == None || Bridge.HandInventory.Registry == None) return;
    for (N = 0; N < Bridge.HandInventory.Registry.Items.Length; ++N)
        if (Bridge.HandInventory.Registry.Items[N].Presenter != None)
        {
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimPitchDegrees = Bridge.FirearmAimPitchDegrees;
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimYawDegrees = Bridge.FirearmAimYawDegrees;
            Bridge.HandInventory.Registry.Items[N].Presenter.FirearmAimRollDegrees = Bridge.FirearmAimRollDegrees;
        }
}

function rotator HandRaw(int H)
{
    return H == 0 ? Bridge.LeftRotation : Bridge.RightRotation;
}

function bool FitPageOpen()
{
    local VRDualHandInput I;
    local int H;
    I = Bridge.HandInventory != None ? Bridge.HandInventory.Input : None;
    if (I == None) return false;
    for (H = 0; H < 2; ++H)
        if (I.IsSelectorOpen(H) && I.Selectors[H] != None && I.Selectors[H].FitPage()) return true;
    return false;
}

// The firearm the fit applies to: the gun being turned, else the first held.
function int FitGun()
{
    local VRWeaponRuntime R;
    local int H;
    if (Bridge.HandInventory == None || Bridge.HandInventory.Registry == None) return -1;
    if (FitGrabHand >= 0 && FitGunHand >= 0)
    {
        R = Bridge.HandInventory.Registry.GetPrimary(FitGunHand);
        if (R != None && R.Presenter != None) return FitGunHand;
    }
    for (H = 0; H < 2; ++H)
    {
        R = Bridge.HandInventory.Registry.GetPrimary(H);
        if (R != None && R.Presenter != None && R.Item != None && Bridge.UsesFirearmProfile(R.Item)) return H;
    }
    return -1;
}

// The free hand's palm on the barrel or fore-end: near the line from the
// trigger grip to the muzzle, ahead of the grip, or at the support contact.
function bool BarrelContact(VRWeaponRuntime R, int H)
{
    local vector Grip, Axis, Palm, Zone;
    local quat ZoneQ;
    local float Length, T;
    if (R == None || R.Presenter == None || R.Presenter.NativeWeaponReady == 0) return false;
    Palm = Bridge.PalmPosition(H);
    if (R.Presenter.GetSupportGripWorld(R.Item, Zone, ZoneQ) && VSize(Palm - Zone) <= 18) return true;
    Grip = R.Presenter.PrimaryGripWorld();
    Axis = R.Presenter.FireLocation - Grip;
    Length = VSize(Axis);
    if (Length < 5) return false;
    T = ((Palm - Grip) dot Axis) / (Length * Length);
    if (T < 0.15 || T > 1.3) return false;
    return VSize(Palm - (Grip + Axis * FClamp(T, 0, 1))) <= 14;
}

function rotator FitCorrection()
{
    local rotator C;
    C.Pitch = int(FClamp(Bridge.FirearmAimPitchDegrees, -80, 80) * 65536.0 / 360.0);
    C.Yaw = int(FClamp(Bridge.FirearmAimYawDegrees, -80, 80) * 65536.0 / 360.0);
    C.Roll = int(FClamp(Bridge.FirearmAimRollDegrees, -80, 80) * 65536.0 / 360.0);
    return C;
}

function UpdateFitGesture()
{
    local VRWeaponRuntime R;
    local int P, O, Bit;
    local bool Down;
    if (Bridge == None) return;
    P = FitPageOpen() ? FitGun() : -1;
    if (P < 0) { EndFitGrab(); FitGripMask = Bridge.NativeValidMask & Bridge.NativeGripMask; return; }
    O = 1 - P;
    Bit = 1 << O;
    R = Bridge.HandInventory.Registry.GetPrimary(P);
    Down = (Bridge.NativeValidMask & Bridge.NativeGripMask & Bit) != 0;
    if (FitGrabHand < 0)
    {
        if (Down && (FitGripMask & Bit) == 0 && (Bridge.NativeValidMask & (1 << P)) != 0 && BarrelContact(R, O))
        {
            FitGunHand = P; FitGrabHand = O;
            FitStartDir = Normal((Bridge.Hands[O].Position - Bridge.Hands[P].Position) << HandRaw(P));
            FitStartUp = (vect(0,0,1) >> HandRaw(O)) << HandRaw(P);
            FitStartCorrection = QuatFromRotator(FitCorrection());
            if (Bridge.HandInventory.Input != None) Bridge.HandInventory.Input.Grenade.Pulse(O, 0.2, 0.04);
        }
    }
    else if (!Down || FitGunHand != P || (Bridge.NativeValidMask & (1 << P)) == 0) EndFitGrab();
    else ApplyFitGrab();
    FitGripMask = Bridge.NativeValidMask & Bridge.NativeGripMask;
}

// Swing: the barrel follows the gripping hand around the gun hand. Twist:
// the gripping hand's roll about that line rolls the gun.
function ApplyFitGrab()
{
    local vector D, U0, U, A, B;
    local quat Swing, NewQ;
    local rotator NewR;
    local float Twist;
    D = (Bridge.Hands[FitGrabHand].Position - Bridge.Hands[FitGunHand].Position) << HandRaw(FitGunHand);
    if (VSize(D) < 4) return;
    D = Normal(D);
    Swing = QuatFindBetween(FitStartDir, D);
    U0 = QuatRotateVector(Swing, FitStartUp);
    U = (vect(0,0,1) >> HandRaw(FitGrabHand)) << HandRaw(FitGunHand);
    A = U0 - D * (U0 dot D);
    B = U - D * (U dot D);
    Twist = (VSize(A) > 0.1 && VSize(B) > 0.1) ? Atan2((A cross B) dot D, A dot B) : 0.0;
    NewQ = QuatProduct(QuatFromAxisAndAngle(D, Twist), QuatProduct(Swing, FitStartCorrection));
    NewR = Normalize(QuatToRotator(NewQ));
    Bridge.FirearmAimPitchDegrees = FClamp(NewR.Pitch * 360.0 / 65536.0, -80, 80);
    Bridge.FirearmAimYawDegrees = FClamp(NewR.Yaw * 360.0 / 65536.0, -80, 80);
    Bridge.FirearmAimRollDegrees = FClamp(NewR.Roll * 360.0 / 65536.0, -80, 80);
    SyncAimLive();
}

function EndFitGrab()
{
    if (FitGrabHand < 0) return;
    if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None)
        Bridge.HandInventory.Input.Grenade.Pulse(FitGrabHand, 0.12, 0.03);
    FitGrabHand = -1;
    SyncAimDegrees();
}

function string FitGestureLabel()
{
    local int P;
    if (FitGrabHand >= 0) return "TURNING THE GUN - LET GO TO KEEP IT";
    P = FitGun();
    if (P < 0) return "HOLD A GUN TO SEE ITS LASER";
    return "OR GRIP THE BARREL WITH YOUR " $ (P == 0 ? "RIGHT" : "LEFT") $ " HAND AND TURN THE GUN";
}

function string FitHint()
{
    if (!Bridge.bUseQuest2GripProfile) return "GUN FIT IS OFF FOR RAW CONTROLLER AIM";
    return "";
}

// ---------------------------------------------------------------------------
// Grab-to-place: the VR menu panel, the gun's ammo counter, the wristwatch.

function bool PlacementActive()
{
    return PlaceKind >= 0;
}

function BeginPlacement(int Kind, VRHandSelector S)
{
    PlaceKind = Clamp(Kind, 0, 2);
    PlaceGrabHand = -1;
    PlaceStickDir = 0;
    PlaceGripMask = Bridge.NativeValidMask & Bridge.NativeGripMask;
    PlaceAxisForward = S.AxisForward; PlaceAxisRight = S.AxisRight; PlaceAxisUp = S.AxisUp;
    // Placing the counter means wanting it shown.
    if (PlaceKind == 1 && !Bridge.bWeaponAmmoReadouts) { Bridge.bWeaponAmmoReadouts = true; Bridge.SavePreferences(); }
}

function FinishPlacement()
{
    if (PlaceKind < 0) return;
    if (PlaceGrabHand >= 0) EndPlaceGrab();
    PlaceKind = -1;
}

function UpdatePlacement()
{
    local VRDualHandInput I;
    local int H, Bit;
    local bool Open;
    if (PlaceKind < 0) return;
    I = Bridge.HandInventory != None ? Bridge.HandInventory.Input : None;
    if (I != None)
        for (H = 0; H < 2; ++H)
            if (I.IsSelectorOpen(H) && I.Selectors[H] != None
                && I.Selectors[H].MenuPage == class'VRHandSelector'.const.PlacePage) Open = true;
    // Closed by the trigger, Y/B, the stick click or lost tracking: done.
    if (!Open) { FinishPlacement(); return; }
    if (PlaceGrabHand >= 0)
    {
        if ((Bridge.NativeValidMask & Bridge.NativeGripMask & (1 << PlaceGrabHand)) == 0) EndPlaceGrab();
        else DragPlacement();
    }
    else
    {
        for (H = 0; H < 2; ++H)
        {
            Bit = 1 << H;
            if ((Bridge.NativeValidMask & Bridge.NativeGripMask & Bit) != 0 && (PlaceGripMask & Bit) == 0
                && BeginPlaceGrab(H)) break;
        }
    }
    PlaceGripMask = Bridge.NativeValidMask & Bridge.NativeGripMask;
    UpdatePlaceSize();
}

// Stick up/down on either hand: one size step, repeating while held.
function UpdatePlaceSize()
{
    local float Y, Now;
    local int Dir;
    if ((Bridge.NativeValidMask & Bridge.NativeStickActiveMask & 1) != 0 && Bridge.LeftStickY == Bridge.LeftStickY
        && Abs(Bridge.LeftStickY) <= 1) Y = Bridge.LeftStickY;
    if ((Bridge.NativeValidMask & Bridge.NativeStickActiveMask & 2) != 0 && Bridge.RightStickY == Bridge.RightStickY
        && Abs(Bridge.RightStickY) <= 1 && Abs(Bridge.RightStickY) > Abs(Y)) Y = Bridge.RightStickY;
    Dir = Y > 0.6 ? 1 : (Y < -0.6 ? -1 : 0);
    if (Dir == 0) { PlaceStickDir = 0; return; }
    Now = Bridge.WorldInfo.RealTimeSeconds;
    if (Dir == PlaceStickDir && Now < PlaceStickTime) return;
    PlaceStickTime = Now + (Dir == PlaceStickDir ? 0.15 : 0.45);
    PlaceStickDir = Dir;
    if (PlaceKind == 0) SetMenuPlacementLive(PlacementValue('Distance'), PlacementValue('Height'), PlacementValue('Scale') + Dir * 0.05, true);
    else if (PlaceKind == 1) { Bridge.WeaponAmmoReadoutScale = FClamp(Bridge.WeaponAmmoReadoutScale + Dir * 0.05, 0.5, 2.0); Bridge.SavePreferences(); }
    else { Bridge.WristwatchScale = FClamp(Bridge.WristwatchScale + Dir * 0.05, 0.5, 2.0); Bridge.SavePreferences(); }
    if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None)
        Bridge.HandInventory.Input.Grenade.Pulse(PlaceStickDir > 0 ? 1 : 0, 0.06, 0.015);
}

function SetMenuPlacementLive(float Distance, float Height, float Scale, bool bSave)
{
    local VRSessionUI Session;
    Session = Bridge.MenuSession();
    Distance = FClamp(Distance, 0.6, 3); Height = FClamp(Height, -0.8, 0.5); Scale = FClamp(Scale, 0.5, 1.5);
    if (Session != None)
    {
        if (bSave) { Session.SetMenuPlacement(Distance, Height, Scale); return; }
        Session.SpatialMenuDistance = Distance;
        Session.SpatialMenuHeight = Height;
        Session.SpatialMenuScale = Scale;
        Session.MirrorMenuPlacement();
        return;
    }
    Bridge.SpatialMenuDistance = Distance;
    Bridge.SpatialMenuHeight = Height;
    Bridge.SpatialMenuScale = Scale;
    if (bSave) Bridge.SavePreferences();
}

function vector PlaceMenuCenter()
{
    return Bridge.HeadPosition + PlaceAxisForward * (PlacementValue('Distance') * 50.0)
        + vect(0,0,1) * (PlacementValue('Height') * 50.0);
}

// The held gun the counter rides on (the dominant hand first) and the
// counter's current pose, exactly as VRSpatialHUD.GetWeaponReadoutTransform.
function bool ReadoutPose(out int GunHand, out vector Position, out vector BoneLocation, out quat RootRotation)
{
    local VRWeaponRuntime R;
    local KFWeapon W;
    local int I, H, Profile, LayoutHand;
    local name RootBone;
    local vector Offset;
    if (Bridge.HandInventory == None) return false;
    for (I = 0; I < 2; ++I)
    {
        H = I == 0 ? Clamp(Bridge.PreferredWeaponHand, 0, 1) : 1 - Clamp(Bridge.PreferredWeaponHand, 0, 1);
        if ((Bridge.NativeValidMask & (1 << H)) == 0) continue;
        R = Bridge.HandInventory.GetHeldForHand(H);
        W = R != None ? R.Item : None;
        if (W == None || W.bDeleteMe || W.MySkelMesh == None) continue;
        Profile = Bridge.FindWeaponProfile(W);
        if (Profile < 0 || Profile >= Bridge.WeaponProfiles.Length) continue;
        RootBone = Bridge.WeaponProfiles[Profile].RootBone;
        if (RootBone == '' || W.MySkelMesh.MatchRefBone(RootBone) < 0) continue;
        RootRotation = W.MySkelMesh.GetBoneQuaternion(RootBone);
        BoneLocation = W.MySkelMesh.GetBoneLocation(RootBone);
        Offset = vect(-5,12,10);
        Offset.X += FClamp(Bridge.WeaponAmmoReadoutForward, -12.0, 12.0);
        Offset.Z += FClamp(Bridge.WeaponAmmoReadoutHeight, -12.0, 12.0);
        LayoutHand = H;
        if (R.PrimaryHand < 0 && R.CarryPrimaryHand >= 0) LayoutHand = R.CarryPrimaryHand;
        if (LayoutHand == 0) Offset.Y = -Offset.Y;
        Position = BoneLocation + QuatRotateVector(RootRotation, Offset);
        GunHand = H;
        return true;
    }
    return false;
}

// The watch's base frame (no saved offset or rotation) and its current pose,
// as VRSpatialHUD.GetWristwatchTransform builds them.
function bool WatchPose(out int StatusHand, out vector Base, out rotator BaseRotation, out vector Fwd, out vector Thm,
    out vector Plm, out vector Position, out rotator Orientation)
{
    local quat BoneQ;
    StatusHand = 1 - Clamp(Bridge.PreferredWeaponHand, 0, 1);
    if ((Bridge.NativeValidMask & (1 << StatusHand)) == 0 && Bridge.AttachedHands[StatusHand] == None) return false;
    if (Bridge.FreeHandPose == None || !Bridge.FreeHandPose.bReady) return false;
    BoneQ = Bridge.RenderedHandRotation(StatusHand);
    Fwd = QuatRotateVector(BoneQ, Bridge.FreeHandPose.LocalForward[StatusHand]);
    Thm = QuatRotateVector(BoneQ, Bridge.FreeHandPose.LocalThumb[StatusHand]);
    Plm = QuatRotateVector(BoneQ, Bridge.FreeHandPose.LocalPalm[StatusHand]);
    Base = Bridge.RenderedHandPosition(StatusHand) - Fwd * 6.38 - Plm * 3.66;
    BaseRotation = OrthoRotation(Plm, Fwd, Normal(Plm cross Fwd));
    Position = Base + Fwd * Bridge.WristwatchOffset.X
        + Thm * (StatusHand == 0 ? Bridge.WristwatchOffset.Y : -Bridge.WristwatchOffset.Y)
        + Plm * Bridge.WristwatchOffset.Z;
    Orientation = Normalize(BaseRotation + Bridge.WristwatchRotation);
    return true;
}

function bool BeginPlaceGrab(int H)
{
    local vector Position, Bone, Base, Fwd, Thm, Plm, Palm;
    local rotator BaseRotation, Orientation;
    local quat RootQ, HandQ;
    local int Other;
    Palm = Bridge.PalmPosition(H);
    if (PlaceKind == 0)
    {
        // Out of reach: any squeeze holds the panel at the end of the ray.
        PlaceGrabStart = Bridge.Hands[H].Position;
        PlaceStartDir = vector(HandRaw(H));
        PlaceStartVec = PlaceMenuCenter() - PlaceGrabStart;
    }
    else if (PlaceKind == 1)
    {
        if (!ReadoutPose(Other, Position, Bone, RootQ) || Other == H
            || VSize(Palm - Position) > 10 * FMax(1, Bridge.WeaponAmmoReadoutScale)) return false;
        PlaceStartVec = Position - Palm;
    }
    else
    {
        if (!WatchPose(Other, Base, BaseRotation, Fwd, Thm, Plm, Position, Orientation) || Other == H
            || VSize(Palm - Position) > 10 * FMax(1, Bridge.WristwatchScale)) return false;
        HandQ = QuatFromRotator(HandRaw(H));
        PlaceStartVec = QuatRotateVector(QuatInvert(HandQ), Position - Palm);
        PlaceGrabRelQ = QuatProduct(QuatInvert(HandQ), QuatFromRotator(Orientation));
    }
    PlaceGrabHand = H;
    if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None)
        Bridge.HandInventory.Input.Grenade.Pulse(H, 0.2, 0.04);
    return true;
}

function DragPlacement()
{
    local vector Position, Bone, Base, Fwd, Thm, Plm, Palm, Target, V, LocalOffset;
    local rotator BaseRotation, Orientation;
    local quat RootQ, HandQ;
    local int Other, H;
    local float Push;
    H = PlaceGrabHand;
    Palm = Bridge.PalmPosition(H);
    if (PlaceKind == 0)
    {
        V = QuatRotateVector(QuatFindBetween(PlaceStartDir, vector(HandRaw(H))), PlaceStartVec);
        Push = (Bridge.Hands[H].Position - PlaceGrabStart) dot PlaceAxisForward;
        V = Normal(V) * FMax(10, VSize(V) + Push * 3);
        Target = Bridge.Hands[H].Position + V;
        SetMenuPlacementLive(((Target - Bridge.HeadPosition) dot PlaceAxisForward) / 50.0,
            (Target.Z - Bridge.HeadPosition.Z) / 50.0, PlacementValue('Scale'), false);
    }
    else if (PlaceKind == 1)
    {
        if (!ReadoutPose(Other, Position, Bone, RootQ) || Other == H) { EndPlaceGrab(); return; }
        LocalOffset = QuatRotateVector(QuatInvert(RootQ), Palm + PlaceStartVec - Bone);
        Bridge.WeaponAmmoReadoutForward = FClamp(LocalOffset.X + 5, -12.0, 12.0);
        Bridge.WeaponAmmoReadoutHeight = FClamp(LocalOffset.Z - 10, -12.0, 12.0);
    }
    else
    {
        if (!WatchPose(Other, Base, BaseRotation, Fwd, Thm, Plm, Position, Orientation) || Other == H) { EndPlaceGrab(); return; }
        HandQ = QuatFromRotator(HandRaw(H));
        Target = Palm + QuatRotateVector(HandQ, PlaceStartVec) - Base;
        Bridge.WristwatchOffset.X = FClamp(Target dot Fwd, -12, 12);
        Bridge.WristwatchOffset.Y = FClamp((Target dot Thm) * (Other == 0 ? 1 : -1), -12, 12);
        Bridge.WristwatchOffset.Z = FClamp(Target dot Plm, -12, 12);
        // The HUD adds this rotator to the base one, so the difference lands
        // the watch exactly at the hand-held orientation.
        Bridge.WristwatchRotation = Normalize(QuatToRotator(QuatProduct(HandQ, PlaceGrabRelQ)) - BaseRotation);
    }
}

function EndPlaceGrab()
{
    if (PlaceGrabHand < 0) return;
    if (Bridge.HandInventory != None && Bridge.HandInventory.Input != None)
        Bridge.HandInventory.Input.Grenade.Pulse(PlaceGrabHand, 0.12, 0.03);
    PlaceGrabHand = -1;
    if (PlaceKind == 0) SetMenuPlacementLive(PlacementValue('Distance'), PlacementValue('Height'), PlacementValue('Scale'), true);
    else Bridge.SavePreferences();
}

function string PlaceTitle()
{
    if (PlaceKind == 0) return "PLACE THE MENU";
    if (PlaceKind == 1) return "PLACE THE AMMO COUNTER";
    return "PLACE THE WATCH";
}

function string PlaceLine(int Line)
{
    local int Other, Size;
    local vector Position, Bone;
    local quat RootQ;
    if (Line == 2) return "TRIGGER OR Y / B: DONE";
    if (Line == 1)
    {
        Size = int((PlaceKind == 0 ? PlacementValue('Scale') : (PlaceKind == 1 ? Bridge.WeaponAmmoReadoutScale : Bridge.WristwatchScale)) * 100 + 0.5);
        return "STICK UP / DOWN: SIZE " $ Size $ "%";
    }
    if (PlaceGrabHand >= 0) return PlaceKind == 2 ? "MOVE AND TURN IT, LET GO TO SET" : "MOVE IT, LET GO TO SET";
    if (PlaceKind == 0) return "SQUEEZE A GRIP, THEN MOVE AND AIM";
    if (PlaceKind == 1)
    {
        if (!ReadoutPose(Other, Position, Bone, RootQ)) return "HOLD A GUN FIRST";
        return "GRIP THE COUNTER WITH YOUR " $ (Other == 0 ? "RIGHT" : "LEFT") $ " HAND";
    }
    return "GRIP THE WATCH WITH YOUR " $ (Bridge.PreferredWeaponHand == 0 ? "LEFT" : "RIGHT") $ " HAND";
}

// The item highlighted where it is: yellow to grab, green while held.
function PlacementPreview(VRHandSelector S)
{
    local vector Center, Position, Bone, Base, Fwd, Thm, Plm;
    local rotator BaseRotation, Orientation;
    local quat RootQ;
    local float HalfWidth, HalfHeight;
    local int Other;
    local byte G, B;
    G = 230; B = PlaceGrabHand >= 0 ? 60 : 0;
    if (PlaceKind == 0)
    {
        Center = PlaceMenuCenter();
        HalfWidth = 43.30127 * PlacementValue('Scale');
        HalfHeight = HalfWidth * 9.0 / 16.0;
        Bridge.DrawDebugLine(Center + PlaceAxisRight * HalfWidth + PlaceAxisUp * HalfHeight,
            Center - PlaceAxisRight * HalfWidth + PlaceAxisUp * HalfHeight, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        Bridge.DrawDebugLine(Center - PlaceAxisRight * HalfWidth + PlaceAxisUp * HalfHeight,
            Center - PlaceAxisRight * HalfWidth - PlaceAxisUp * HalfHeight, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        Bridge.DrawDebugLine(Center - PlaceAxisRight * HalfWidth - PlaceAxisUp * HalfHeight,
            Center + PlaceAxisRight * HalfWidth - PlaceAxisUp * HalfHeight, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        Bridge.DrawDebugLine(Center + PlaceAxisRight * HalfWidth - PlaceAxisUp * HalfHeight,
            Center + PlaceAxisRight * HalfWidth + PlaceAxisUp * HalfHeight, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        Bridge.DrawDebugBox(Center, vect(2, 2, 2), PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        if (PlaceGrabHand >= 0) Bridge.DrawDebugLine(Bridge.Hands[PlaceGrabHand].Position, Center, 60, G, B, false);
        return;
    }
    if (PlaceKind == 1)
    {
        if (!ReadoutPose(Other, Position, Bone, RootQ)) return;
        Bridge.DrawDebugSphere(Position, 5 * FClamp(Bridge.WeaponAmmoReadoutScale, 0.5, 2.0), 12, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
        return;
    }
    if (!WatchPose(Other, Base, BaseRotation, Fwd, Thm, Plm, Position, Orientation)) return;
    Bridge.DrawDebugSphere(Position, 5 * FClamp(Bridge.WristwatchScale, 0.5, 2.0), 12, PlaceGrabHand >= 0 ? 60 : 255, G, B, false);
}

defaultproperties
{
    FitGunHand=-1
    FitGrabHand=-1
    PlaceKind=-1
    PlaceGrabHand=-1
}
