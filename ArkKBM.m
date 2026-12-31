#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// Codes spéciaux pour les boutons souris (stockés dans gBinds comme NSInteger)
static const NSInteger kArkBindNone        = 0;
static const NSInteger kArkBindMouseLeft   = -1;
static const NSInteger kArkBindMouseRight  = -2;
static const NSInteger kArkBindMouseMiddle = -3;

// Liste des actions remappables
typedef NS_ENUM(NSInteger, ArkKBMActionID) {
    ArkActionToggleLock = 0,
    ArkActionToggleMenu,
    ArkActionMoveFwd,
    ArkActionMoveBack,
    ArkActionMoveLeft,
    ArkActionMoveRight,
    ArkActionBtnA,
    ArkActionBtnB,
    ArkActionBtnX,
    ArkActionBtnY,
    ArkActionR2,
    ArkActionL2,
    ArkActionR1,
    ArkActionL1,
    ArkActionL3,
    ArkActionR3,
    ArkActionMenu,
    ArkActionOptions,
    ArkActionDpadUp,
    ArkActionDpadDown,
    ArkActionDpadLeft,
    ArkActionDpadRight,
    ArkActionCount
};

typedef struct {
    const char *saveKey;
    const char *label;
} ArkKBMActionMeta;

static const ArkKBMActionMeta kArkActions[ArkActionCount] = {
    { "toggle_lock", "Verrou caméra (On/Off)" },
    { "toggle_menu", "Ouvrir / fermer ce menu" },
    { "move_fwd",    "Avancer (Stick G +Y)" },
    { "move_back",   "Reculer (Stick G -Y)" },
    { "move_left",   "Gauche (Stick G -X)" },
    { "move_right",  "Droite (Stick G +X)" },
    { "btn_a",       "Sauter / Valider (A)" },
    { "btn_b",       "Accroupir / Retour (B)" },
    { "btn_x",       "Recharger / Action (X)" },
    { "btn_y",       "Utiliser / Interagir (Y)" },
    { "btn_r2",      "Attaquer / Tirer (R2)" },
    { "btn_l2",      "Action secondaire (L2)" },
    { "btn_r1",      "Épaule droite (R1)" },
    { "btn_l1",      "Épaule gauche (L1)" },
    { "btn_l3",      "Sprint (L3)" },
    { "btn_r3",      "Clic stick droit (R3)" },
    { "btn_menu",    "Inventaire / Menu (Menu)" },
    { "btn_options", "Options (Options)" },
    { "dpad_up",     "Croix Haut (D-Pad ↑)" },
    { "dpad_down",   "Croix Bas (D-Pad ↓)" },
    { "dpad_left",   "Croix Gauche (D-Pad ←)" },
    { "dpad_right",  "Croix Droite (D-Pad →)" }
};

static NSString * const kArkDefaultsPrefix = @"ArkKBM_v2_";

// --- État global ---
static GCController *gVirtualController = nil;
static NSTimer *gTickTimer = nil;
static NSMutableSet<NSString *> *gHookedVCClasses = nil;
static BOOL gStarted = NO;

static BOOL gPointerLocked = NO;
static BOOL gMenuOpen = NO;
static NSInteger gCapturingIndex = -1;
static CFTimeInterval gCaptureStartTime = 0.0;
static NSString *gLastInputText = @"—";

static float gMouseSensitivity = 0.045f;
static float gMouseDeadzone    = 0.00f;
static BOOL  gInvertMouseY     = NO;
static BOOL  gQwertzLabels     = YES;
static BOOL  gManualCallbacks  = YES;

static float gMouseAccumX = 0.0f;
static float gMouseAccumY = 0.0f;

static NSInteger gBinds[ArkActionCount];
static BOOL gActionPressed[ArkActionCount];

static NSArray<GCController *> *(*gOrigControllers)(id, SEL) = NULL;
static GCController *(*gOrigCurrent)(id, SEL) = NULL;
typedef BOOL (*ArkKBM_PrefersPointerLockedFn)(id, SEL);

@class ArkKBMPassthroughWindow;
@class ArkKBMOverlayVC;
static ArkKBMPassthroughWindow *gOverlayWindow = nil;
static ArkKBMOverlayVC *gOverlayVC = nil;

// --- Déclarations anticipées ---
static void ArkKBM_refreshOverlayUI(void);
static void ArkKBM_setMenuOpen(BOOL open);
static void ArkKBM_resetAllInputs(void);
static void ArkKBM_updatePointerLock(void);

// --- Utilitaires couleurs ---
static inline UIColor *ArkColorBgPanel(void)     { return [UIColor colorWithRed:0.06f green:0.06f blue:0.09f alpha:0.94f]; }
static inline UIColor *ArkColorSidebar(void)     { return [UIColor colorWithRed:0.04f green:0.04f blue:0.06f alpha:0.96f]; }
static inline UIColor *ArkColorRowAlt(void)      { return [UIColor colorWithRed:0.10f green:0.10f blue:0.14f alpha:0.85f]; }
static inline UIColor *ArkColorButton(void)      { return [UIColor colorWithRed:0.16f green:0.17f blue:0.24f alpha:1.00f]; }
static inline UIColor *ArkColorAccent(void)      { return [UIColor colorWithRed:0.58f green:0.22f blue:0.92f alpha:1.00f]; }
static inline UIColor *ArkColorAccentSoft(void)  { return [UIColor colorWithRed:0.58f green:0.22f blue:0.92f alpha:0.22f]; }
static inline UIColor *ArkColorTextMuted(void)   { return [UIColor colorWithRed:0.72f green:0.73f blue:0.80f alpha:1.00f]; }

static inline float ArkKBM_clamp(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static NSInteger ArkKBM_defaultBindForAction(ArkKBMActionID action) {
    if (action == ArkActionToggleLock) return GCKeyCodeTab;
    if (action == ArkActionToggleMenu) return GCKeyCodeF1;
    if (action == ArkActionMoveFwd)    return GCKeyCodeKeyW;
    if (action == ArkActionMoveBack)   return GCKeyCodeKeyS;
    if (action == ArkActionMoveLeft)   return GCKeyCodeKeyA;
    if (action == ArkActionMoveRight)  return GCKeyCodeKeyD;
    if (action == ArkActionBtnA)       return GCKeyCodeSpacebar;
    if (action == ArkActionBtnB)       return GCKeyCodeKeyC;
    if (action == ArkActionBtnX)       return GCKeyCodeKeyR;
    if (action == ArkActionBtnY)       return GCKeyCodeKeyE;
    if (action == ArkActionR2)         return kArkBindMouseLeft;
    if (action == ArkActionL2)         return kArkBindMouseRight;
    if (action == ArkActionR1)         return GCKeyCodeKeyF;
    if (action == ArkActionL1)         return GCKeyCodeKeyQ;
    if (action == ArkActionL3)         return GCKeyCodeLeftShift;
    if (action == ArkActionR3)         return GCKeyCodeKeyX;
    if (action == ArkActionMenu)       return GCKeyCodeKeyI;
    if (action == ArkActionOptions)    return GCKeyCodeKeyO;
    if (action == ArkActionDpadUp)     return GCKeyCodeUpArrow;
    if (action == ArkActionDpadDown)   return GCKeyCodeDownArrow;
    if (action == ArkActionDpadLeft)   return GCKeyCodeLeftArrow;
    if (action == ArkActionDpadRight)  return GCKeyCodeRightArrow;
    return kArkBindNone;
}

static NSString *ArkKBM_keyDisplayName(NSInteger code) {
    if (code == kArkBindNone)        return @"—";
    if (code == kArkBindMouseLeft)   return @"Clic G";
    if (code == kArkBindMouseRight)  return @"Clic D";
    if (code == kArkBindMouseMiddle) return @"Clic M";

    // Lettres (QWERTZ inverse l'affichage de Y et Z)
    if (code == GCKeyCodeKeyA) return @"A";
    if (code == GCKeyCodeKeyB) return @"B";
    if (code == GCKeyCodeKeyC) return @"C";
    if (code == GCKeyCodeKeyD) return @"D";
    if (code == GCKeyCodeKeyE) return @"E";
    if (code == GCKeyCodeKeyF) return @"F";
    if (code == GCKeyCodeKeyG) return @"G";
    if (code == GCKeyCodeKeyH) return @"H";
    if (code == GCKeyCodeKeyI) return @"I";
    if (code == GCKeyCodeKeyJ) return @"J";
    if (code == GCKeyCodeKeyK) return @"K";
    if (code == GCKeyCodeKeyL) return @"L";
    if (code == GCKeyCodeKeyM) return @"M";
    if (code == GCKeyCodeKeyN) return @"N";
    if (code == GCKeyCodeKeyO) return @"O";
    if (code == GCKeyCodeKeyP) return @"P";
    if (code == GCKeyCodeKeyQ) return @"Q";
    if (code == GCKeyCodeKeyR) return @"R";
    if (code == GCKeyCodeKeyS) return @"S";
    if (code == GCKeyCodeKeyT) return @"T";
    if (code == GCKeyCodeKeyU) return @"U";
    if (code == GCKeyCodeKeyV) return @"V";
    if (code == GCKeyCodeKeyW) return @"W";
    if (code == GCKeyCodeKeyX) return @"X";
    if (code == GCKeyCodeKeyY) return gQwertzLabels ? @"Z" : @"Y";
    if (code == GCKeyCodeKeyZ) return gQwertzLabels ? @"Y" : @"Z";

    // Chiffres
    if (code == GCKeyCodeOne)   return @"1";
    if (code == GCKeyCodeTwo)   return @"2";
    if (code == GCKeyCodeThree) return @"3";
    if (code == GCKeyCodeFour)  return @"4";
    if (code == GCKeyCodeFive)  return @"5";
    if (code == GCKeyCodeSix)   return @"6";
    if (code == GCKeyCodeSeven) return @"7";
    if (code == GCKeyCodeEight) return @"8";
    if (code == GCKeyCodeNine)  return @"9";
    if (code == GCKeyCodeZero)  return @"0";

    // Touches de contrôle et modificateurs
    if (code == GCKeyCodeTab)               return @"Tab";
    if (code == GCKeyCodeSpacebar)          return @"Espace";
    if (code == GCKeyCodeReturnOrEnter)     return @"Entrée";
    if (code == GCKeyCodeEscape)            return @"Échap";
    if (code == GCKeyCodeDeleteOrBackspace) return @"Retour";
    if (code == GCKeyCodeCapsLock)          return @"VerrMaj";
    if (code == GCKeyCodeLeftShift)         return @"LShift";
    if (code == GCKeyCodeRightShift)        return @"RShift";
    if (code == GCKeyCodeLeftControl)       return @"LCtrl";
    if (code == GCKeyCodeRightControl)      return @"RCtrl";
    if (code == GCKeyCodeLeftAlt)           return @"LAlt";
    if (code == GCKeyCodeRightAlt)          return @"RAlt";
    if (code == GCKeyCodeLeftGUI)           return @"LCmd";
    if (code == GCKeyCodeRightGUI)          return @"RCmd";

    // Flèches
    if (code == GCKeyCodeUpArrow)    return @"↑";
    if (code == GCKeyCodeDownArrow)  return @"↓";
    if (code == GCKeyCodeLeftArrow)  return @"←";
    if (code == GCKeyCodeRightArrow) return @"→";

    // Ponctuation courante (position physique US)
    if (code == GCKeyCodeOpenBracket)       return @"[";
    if (code == GCKeyCodeCloseBracket)      return @"]";
    if (code == GCKeyCodeHyphen)            return @"-";
    if (code == GCKeyCodeEqualSign)         return @"=";
    if (code == GCKeyCodeBackslash)         return @"\\";
    if (code == GCKeyCodeSemicolon)         return @";";
    if (code == GCKeyCodeQuote)             return @"'";
    if (code == GCKeyCodeGraveAccentAndTilde) return @"`";
    if (code == GCKeyCodeComma)             return @",";
    if (code == GCKeyCodePeriod)            return @".";
    if (code == GCKeyCodeSlash)             return @"/";

    // Touches fonction
    if (code == GCKeyCodeF1)  return @"F1";
    if (code == GCKeyCodeF2)  return @"F2";
    if (code == GCKeyCodeF3)  return @"F3";
    if (code == GCKeyCodeF4)  return @"F4";
    if (code == GCKeyCodeF5)  return @"F5";
    if (code == GCKeyCodeF6)  return @"F6";
    if (code == GCKeyCodeF7)  return @"F7";
    if (code == GCKeyCodeF8)  return @"F8";
    if (code == GCKeyCodeF9)  return @"F9";
    if (code == GCKeyCodeF10) return @"F10";
    if (code == GCKeyCodeF11) return @"F11";
    if (code == GCKeyCodeF12) return @"F12";

    return [NSString stringWithFormat:@"Key#%ld", (long)code];
}
