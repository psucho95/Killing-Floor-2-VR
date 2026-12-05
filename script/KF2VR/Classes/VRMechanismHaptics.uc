// Mechanical signatures use separate attacks, gaps and settling impulses.
// Continuous spring pressure is a short-lived request, never a latched rumble.
class VRMechanismHaptics extends Object;

const SlideRear=0;
const SlideForward=1;
const PumpRear=2;
const PumpForward=3;
const BoltRear=4;
const BoltClose=5;
const CylinderClose=6;
const GunImpact=7;
const Contact=8;
const ChestSlideRear=9;
const ChestSlideForward=10;
// Shotgun/lever feel: a spent action owes its cycle, an empty trigger, a
// closing stroke that chambers a round or closes on nothing, a lever opening
// and a full tube.
const CycleOwed=11;
const DryFire=12;
const Chambered=13;
const EmptyStroke=14;
const LeverOpen=15;
const TubeFull=16;

struct Step
{
    var int Pattern;
    var float At, Level, Length;
};
struct Playing
{
    var int Pattern, Next;
    var float Start;
    var bool bActive;
};
var array<Step> Steps;
var Playing Hands[2];
var VRHandsBridge Bridge;
var float ForceUntil[2], ForceStrength[2], ForceLength[2], NextForce[2], NextDrag[2];

static function VRMechanismHaptics ForBridge(VRHandsBridge B)
{
    if (B != None && B.RootBridge != None) B = B.RootBridge;
    return (B != None && B.HandInventory != None) ? B.HandInventory.MechanismHaptics : None;
}

static function Emit(VRHandsBridge B, int Pattern, int Mask)
{
    local VRMechanismHaptics H;
    H = ForBridge(B);
    if (H != None) H.Play(Pattern, Mask);
}

function Play(int Pattern, int Mask)
{
    local int I;
    if (Bridge == None) return;
    for (I = 0; I < 2; ++I)
    {
        if ((Mask & (1 << I)) == 0) continue;
        // A light contact must not replace an impact's settling beats.
        if (Hands[I].bActive && ((Pattern == Contact && Hands[I].Pattern != Contact)
            || (Hands[I].Pattern == GunImpact && Pattern != GunImpact))) continue;
        Hands[I].Pattern = Pattern; Hands[I].Next = 0;
        Hands[I].Start = Bridge.WorldInfo.RealTimeSeconds; Hands[I].bActive = true;
        ForceUntil[I] = 0;
    }
    Update();
}

function Spring(int Mask, optional bool bChest)
{
    local int I;
    if (Bridge == None) return;
    for (I = 0; I < 2; ++I)
        if ((Mask & (1 << I)) != 0)
        {
            ForceUntil[I] = Bridge.WorldInfo.RealTimeSeconds + 0.035;
            ForceStrength[I] = bChest ? 0.25 : 0.10;
            ForceLength[I] = bChest ? 0.018 : 0.009;
        }
}

function Drag(int Mask, optional float ChestPull=-1)
{
    local int I;
    local float Time;
    if (Bridge == None) return;
    Time = Bridge.WorldInfo.RealTimeSeconds;
    for (I = 0; I < 2; ++I)
        if ((Mask & (1 << I)) != 0 && Time >= NextDrag[I])
        {
            // Chest contact transmits resistance into the gun hand. Give it
            // a felt movement pulse, rising toward the stop; preserve the
            // light texture used for a palm or another gun.
            Bridge.QueueReloadHaptic(1 << I, ChestPull >= 0 ? 0.45 + 0.25 * FClamp(ChestPull, 0, 1) : 0.22,
                ChestPull >= 0 ? 0.020 : 0.006);
            NextDrag[I] = Time + (ChestPull >= 0 ? 0.045 : 0.028);
        }
}

function Update()
{
    local int I, N;
    local float Time, Elapsed;
    if (Bridge == None) return;
    Time = Bridge.WorldInfo.RealTimeSeconds;
    for (I = 0; I < 2; ++I)
    {
        if ((Bridge.NativeValidMask & Bridge.NativeGripActiveMask & (1 << I)) == 0)
        { Hands[I].bActive = false; ForceUntil[I] = 0; continue; }
        if (Hands[I].bActive)
        {
            Elapsed = Time - Hands[I].Start;
            for (N = Hands[I].Next; N < Steps.Length; ++N)
            {
                if (Steps[N].Pattern != Hands[I].Pattern) continue;
                if (Steps[N].At > Elapsed) break;
                // A frame stall must not replay a burst of overdue impacts.
                if (Elapsed - Steps[N].At < 0.04)
                    Bridge.QueueReloadHaptic(1 << I, Steps[N].Level, Steps[N].Length);
            }
            Hands[I].Next = N;
            if (N >= Steps.Length) Hands[I].bActive = false;
        }
        if (ForceUntil[I] > Time && Time >= NextForce[I])
        {
            Bridge.QueueReloadHaptic(1 << I, ForceStrength[I], ForceLength[I]);
            NextForce[I] = Time + 0.045;
        }
    }
}

function Shutdown()
{
    Hands[0].bActive = false; Hands[1].bActive = false;
    ForceUntil[0] = 0; ForceUntil[1] = 0; Bridge = None;
}

defaultproperties
{
    // Beats are 50-80 ms: shorter ones are barely felt on Quest 3 controllers.
    // Rear impact and catch; forward snap and short spring/body resonance.
    Steps(0)=(Pattern=0,At=0,Level=1,Length=0.060)
    Steps(1)=(Pattern=0,At=0.085,Level=0.50,Length=0.035)
    Steps(2)=(Pattern=1,At=0,Level=0.70,Length=0.030)
    Steps(3)=(Pattern=1,At=0.040,Level=1,Length=0.065)
    Steps(4)=(Pattern=1,At=0.125,Level=0.35,Length=0.035)
    // Pump travel ends in a heavier, broader mechanical stop.
    Steps(5)=(Pattern=2,At=0,Level=0.90,Length=0.070)
    Steps(6)=(Pattern=2,At=0.095,Level=0.45,Length=0.040)
    Steps(7)=(Pattern=3,At=0,Level=1,Length=0.080)
    Steps(8)=(Pattern=3,At=0.105,Level=0.55,Length=0.045)
    // Bolt/lever rear stop and a two-part closing/latching signature.
    Steps(9)=(Pattern=4,At=0,Level=0.85,Length=0.055)
    Steps(10)=(Pattern=4,At=0.080,Level=0.55,Length=0.035)
    Steps(11)=(Pattern=5,At=0,Level=0.70,Length=0.050)
    Steps(12)=(Pattern=5,At=0.075,Level=0.95,Length=0.055)
    Steps(13)=(Pattern=6,At=0,Level=0.95,Length=0.060)
    Steps(14)=(Pattern=6,At=0.085,Level=0.60,Length=0.035)
    // Gun strike: hard contact, lower body resonance, then decay.
    Steps(15)=(Pattern=7,At=0,Level=1,Length=0.080)
    Steps(16)=(Pattern=7,At=0.105,Level=0.65,Length=0.045)
    Steps(17)=(Pattern=7,At=0.170,Level=0.30,Length=0.035)
    Steps(18)=(Pattern=8,At=0,Level=0.35,Length=0.030)
    Steps(19)=(Pattern=8,At=0.045,Level=0.18,Length=0.020)
    // A one-handed chest rack needs a distinct stop in the holding hand,
    // followed by body resonance; the spring return has its own snap.
    Steps(20)=(Pattern=9,At=0,Level=1,Length=0.080)
    Steps(21)=(Pattern=9,At=0.105,Level=0.50,Length=0.040)
    Steps(22)=(Pattern=10,At=0,Level=0.70,Length=0.030)
    Steps(23)=(Pattern=10,At=0.045,Level=1,Length=0.080)
    Steps(24)=(Pattern=10,At=0.150,Level=0.35,Length=0.035)
    // Owed cycle: two short ticks once the shot's recoil has passed.
    Steps(25)=(Pattern=11,At=0.060,Level=0.60,Length=0.040)
    Steps(26)=(Pattern=11,At=0.140,Level=0.60,Length=0.040)
    // Empty trigger: one long, soft, dull buzz.
    Steps(27)=(Pattern=12,At=0,Level=0.30,Length=0.110)
    // A stroke that chambers a round: three hard beats, unlike any other.
    Steps(28)=(Pattern=13,At=0,Level=1,Length=0.070)
    Steps(29)=(Pattern=13,At=0.090,Level=1,Length=0.060)
    Steps(30)=(Pattern=13,At=0.170,Level=0.55,Length=0.050)
    // A stroke that closes on nothing: one weak beat.
    Steps(31)=(Pattern=14,At=0,Level=0.35,Length=0.050)
    // Lever thrown open: hard rear stop and a lighter catch.
    Steps(32)=(Pattern=15,At=0,Level=0.85,Length=0.060)
    Steps(33)=(Pattern=15,At=0.080,Level=0.45,Length=0.040)
    // Tube full: two equal pulses.
    Steps(34)=(Pattern=16,At=0.120,Level=0.90,Length=0.060)
    Steps(35)=(Pattern=16,At=0.220,Level=0.90,Length=0.060)
}
