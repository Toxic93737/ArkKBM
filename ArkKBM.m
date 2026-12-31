#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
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

// --- Sauvegarde / chargement NSUserDefaults ---
static void ArkKBM_loadConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    for (NSInteger i = 0; i < ArkActionCount; i++) {
        NSString *key = [NSString stringWithFormat:@"%@bind_%s", kArkDefaultsPrefix, kArkActions[i].saveKey];
        if ([ud objectForKey:key] != nil) {
            gBinds[i] = [ud integerForKey:key];
        } else {
            gBinds[i] = ArkKBM_defaultBindForAction((ArkKBMActionID)i);
        }
    }
    NSString *kSens = [kArkDefaultsPrefix stringByAppendingString:@"sens"];
    if ([ud objectForKey:kSens] != nil) gMouseSensitivity = ArkKBM_clamp([ud floatForKey:kSens], 0.005f, 0.250f);

    NSString *kDz = [kArkDefaultsPrefix stringByAppendingString:@"deadzone"];
    if ([ud objectForKey:kDz] != nil) gMouseDeadzone = ArkKBM_clamp([ud floatForKey:kDz], 0.0f, 0.35f);

    NSString *kInv = [kArkDefaultsPrefix stringByAppendingString:@"invertY"];
    if ([ud objectForKey:kInv] != nil) gInvertMouseY = [ud boolForKey:kInv];

    NSString *kQw = [kArkDefaultsPrefix stringByAppendingString:@"qwertz"];
    if ([ud objectForKey:kQw] != nil) gQwertzLabels = [ud boolForKey:kQw];

    NSString *kCb = [kArkDefaultsPrefix stringByAppendingString:@"manualCB"];
    if ([ud objectForKey:kCb] != nil) gManualCallbacks = [ud boolForKey:kCb];
}

static void ArkKBM_saveBind(NSInteger idx) {
    if (idx < 0 || idx >= ArkActionCount) return;
    NSString *key = [NSString stringWithFormat:@"%@bind_%s", kArkDefaultsPrefix, kArkActions[idx].saveKey];
    [[NSUserDefaults standardUserDefaults] setInteger:gBinds[idx] forKey:key];
}

static void ArkKBM_saveSettings(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setFloat:gMouseSensitivity forKey:[kArkDefaultsPrefix stringByAppendingString:@"sens"]];
    [ud setFloat:gMouseDeadzone    forKey:[kArkDefaultsPrefix stringByAppendingString:@"deadzone"]];
    [ud setBool:gInvertMouseY      forKey:[kArkDefaultsPrefix stringByAppendingString:@"invertY"]];
    [ud setBool:gQwertzLabels      forKey:[kArkDefaultsPrefix stringByAppendingString:@"qwertz"]];
    [ud setBool:gManualCallbacks   forKey:[kArkDefaultsPrefix stringByAppendingString:@"manualCB"]];
}

static void ArkKBM_resetAllBindsToDefault(void) {
    for (NSInteger i = 0; i < ArkActionCount; i++) {
        gBinds[i] = ArkKBM_defaultBindForAction((ArkKBMActionID)i);
        ArkKBM_saveBind(i);
    }
    ArkKBM_resetAllInputs();
    ArkKBM_refreshOverlayUI();
}

// --- Envoi des états à la manette virtuelle ---
static void ArkKBM_setButton(GCControllerButtonInput *btn, float value) {
    if (!btn || !gVirtualController) return;
    float prevVal = btn.value;
    BOOL prevPressed = btn.isPressed;
    BOOL nowPressed = value > 0.1f;
    if (fabsf(prevVal - value) < 0.001f && prevPressed == nowPressed) {
        return;
    }
    [btn setValue:value];
    if (!gManualCallbacks) return;

    if (btn.valueChangedHandler) {
        btn.valueChangedHandler(btn, value, nowPressed);
    }
    if (prevPressed != nowPressed && btn.pressedChangedHandler) {
        btn.pressedChangedHandler(btn, value, nowPressed);
    }
    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (gp && gp.valueChangedHandler) {
        gp.valueChangedHandler(gp, btn);
    }
}

static void ArkKBM_setStick(GCControllerDirectionPad *pad, float x, float y) {
    if (!pad || !gVirtualController) return;
    if (fabsf(pad.xAxis.value - x) < 0.001f && fabsf(pad.yAxis.value - y) < 0.001f) {
        return;
    }
    [pad setValueForXAxis:x yAxis:y];
    if (!gManualCallbacks) return;

    if (pad.valueChangedHandler) {
        pad.valueChangedHandler(pad, x, y);
    }
    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (gp && gp.valueChangedHandler) {
        gp.valueChangedHandler(gp, pad);
    }
}

static void ArkKBM_resetAllInputs(void) {
    gMouseAccumX = 0.0f;
    gMouseAccumY = 0.0f;
    memset(gActionPressed, 0, sizeof(gActionPressed));

    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (!gp) return;

    ArkKBM_setStick(gp.leftThumbstick, 0.0f, 0.0f);
    ArkKBM_setStick(gp.rightThumbstick, 0.0f, 0.0f);
    ArkKBM_setStick(gp.dpad, 0.0f, 0.0f);
    ArkKBM_setButton(gp.buttonA, 0.0f);
    ArkKBM_setButton(gp.buttonB, 0.0f);
    ArkKBM_setButton(gp.buttonX, 0.0f);
    ArkKBM_setButton(gp.buttonY, 0.0f);
    ArkKBM_setButton(gp.leftShoulder, 0.0f);
    ArkKBM_setButton(gp.rightShoulder, 0.0f);
    ArkKBM_setButton(gp.leftTrigger, 0.0f);
    ArkKBM_setButton(gp.rightTrigger, 0.0f);
    ArkKBM_setButton(gp.leftThumbstickButton, 0.0f);
    ArkKBM_setButton(gp.rightThumbstickButton, 0.0f);
    ArkKBM_setButton(gp.buttonMenu, 0.0f);
    ArkKBM_setButton(gp.buttonOptions, 0.0f);
}

// --- Verrouillage curseur ---
static void ArkKBM_hookVCClass(Class cls) {
    if (!cls) return;
    if (!gHookedVCClasses) {
        gHookedVCClasses = [NSMutableSet set];
    }
    NSString *name = NSStringFromClass(cls);
    if ([gHookedVCClasses containsObject:name]) return;

    if (cls != [UIViewController class]) {
        unsigned int count = 0;
        BOOL overrides = NO;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            if (method_getName(methods[i]) == @selector(prefersPointerLocked)) {
                overrides = YES;
                break;
            }
        }
        free(methods);
        if (!overrides) return;
    }

    Method m = class_getInstanceMethod(cls, @selector(prefersPointerLocked));
    if (!m) return;

    ArkKBM_PrefersPointerLockedFn orig = (ArkKBM_PrefersPointerLockedFn)method_getImplementation(m);
    IMP newIMP = imp_implementationWithBlock(^BOOL(UIViewController *vc) {
        if (gPointerLocked && !gMenuOpen) return YES;
        return orig ? orig(vc, @selector(prefersPointerLocked)) : NO;
    });
    method_setImplementation(m, newIMP);
    [gHookedVCClasses addObject:name];
}

static void ArkKBM_updateVCAndChildren(UIViewController *vc) {
    if (!vc) return;
    for (Class c = [vc class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        ArkKBM_hookVCClass(c);
    }
    [vc setNeedsUpdateOfPrefersPointerLocked];
    for (UIViewController *child in vc.childViewControllers) {
        ArkKBM_updateVCAndChildren(child);
    }
    if (vc.presentedViewController) {
        ArkKBM_updateVCAndChildren(vc.presentedViewController);
    }
}

static void ArkKBM_updatePointerLock(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *w in ws.windows) {
                if (w.rootViewController) {
                    ArkKBM_updateVCAndChildren(w.rootViewController);
                }
            }
        }
        ArkKBM_refreshOverlayUI();
    });
}

// --- Boucle 60 Hz ---
static void ArkKBM_tick(void) {
    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (!gp || !gPointerLocked || gMenuOpen) return;

    // Stick gauche (déplacement)
    float mx = (gActionPressed[ArkActionMoveRight] ? 1.0f : 0.0f) - (gActionPressed[ArkActionMoveLeft] ? 1.0f : 0.0f);
    float my = (gActionPressed[ArkActionMoveFwd]   ? 1.0f : 0.0f) - (gActionPressed[ArkActionMoveBack] ? 1.0f : 0.0f);
    float mlen = sqrtf(mx * mx + my * my);
    if (mlen > 1.0f) {
        mx /= mlen;
        my /= mlen;
    }
    ArkKBM_setStick(gp.leftThumbstick, mx, my);

    // Stick droit (caméra souris avec compensation radiale de zone morte)
    float rx = gMouseAccumX * gMouseSensitivity;
    float ry = gMouseAccumY * gMouseSensitivity;
    if (gInvertMouseY) ry = -ry;
    gMouseAccumX = 0.0f;
    gMouseAccumY = 0.0f;
    float rlen = sqrtf(rx * rx + ry * ry);
    if (rlen > 0.0001f) {
        float clampedLen = rlen > 1.0f ? 1.0f : rlen;
        float outLen = gMouseDeadzone + (1.0f - gMouseDeadzone) * clampedLen;
        rx = (rx / rlen) * outLen;
        ry = (ry / rlen) * outLen;
    } else {
        rx = 0.0f;
        ry = 0.0f;
    }
    ArkKBM_setStick(gp.rightThumbstick, rx, ry);

    // D-Pad
    float dx = (gActionPressed[ArkActionDpadRight] ? 1.0f : 0.0f) - (gActionPressed[ArkActionDpadLeft] ? 1.0f : 0.0f);
    float dy = (gActionPressed[ArkActionDpadUp]    ? 1.0f : 0.0f) - (gActionPressed[ArkActionDpadDown] ? 1.0f : 0.0f);
    ArkKBM_setStick(gp.dpad, dx, dy);

    // Boutons
    ArkKBM_setButton(gp.buttonA,               gActionPressed[ArkActionBtnA]    ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonB,               gActionPressed[ArkActionBtnB]    ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonX,               gActionPressed[ArkActionBtnX]    ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonY,               gActionPressed[ArkActionBtnY]    ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.rightTrigger,          gActionPressed[ArkActionR2]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftTrigger,           gActionPressed[ArkActionL2]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.rightShoulder,         gActionPressed[ArkActionR1]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftShoulder,          gActionPressed[ArkActionL1]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftThumbstickButton,  gActionPressed[ArkActionL3]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.rightThumbstickButton, gActionPressed[ArkActionR3]      ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonMenu,            gActionPressed[ArkActionMenu]    ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonOptions,         gActionPressed[ArkActionOptions] ? 1.0f : 0.0f);
}

// --- Traitement unifié clavier + boutons souris ---
static void ArkKBM_handleInputCode(NSInteger code, BOOL pressed) {
    if (pressed) {
        gLastInputText = ArkKBM_keyDisplayName(code);
    }

    // Mode écoute ("Input" cliqué dans le menu)
    if (gCapturingIndex >= 0) {
        if (!pressed) return;
        if (code < 0 && (CACurrentMediaTime() - gCaptureStartTime) < 0.25) {
            return; // Ignore le clic ayant servi à appuyer sur "Input"
        }
        gBinds[gCapturingIndex] = code;
        ArkKBM_saveBind(gCapturingIndex);
        gCapturingIndex = -1;
        ArkKBM_resetAllInputs();
        ArkKBM_refreshOverlayUI();
        return;
    }

    // Raccourci d'ouverture / fermeture du menu (actif même menu ouvert)
    if (gBinds[ArkActionToggleMenu] != kArkBindNone && code == gBinds[ArkActionToggleMenu]) {
        if (pressed) {
            ArkKBM_setMenuOpen(!gMenuOpen);
        }
        return;
    }

    if (gMenuOpen) {
        if (pressed) ArkKBM_refreshOverlayUI();
        return;
    }

    // Raccourci de verrouillage caméra
    if (gBinds[ArkActionToggleLock] != kArkBindNone && code == gBinds[ArkActionToggleLock]) {
        if (pressed) {
            gPointerLocked = !gPointerLocked;
            if (!gPointerLocked) {
                ArkKBM_resetAllInputs();
            }
            ArkKBM_updatePointerLock();
        }
        return;
    }

    if (!gPointerLocked) return;

    for (NSInteger i = 0; i < ArkActionCount; i++) {
        if (i == ArkActionToggleLock || i == ArkActionToggleMenu) continue;
        if (gBinds[i] != kArkBindNone && gBinds[i] == code) {
            gActionPressed[i] = pressed;
        }
    }
}

static void ArkKBM_attachKeyboard(GCKeyboard *kb) {
    if (!kb || !kb.keyboardInput) return;
    kb.handlerQueue = dispatch_get_main_queue();
    kb.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *input, GCControllerButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
        (void)input;
        (void)key;
        ArkKBM_handleInputCode((NSInteger)keyCode, pressed);
    };
}

static void ArkKBM_attachMouse(GCMouse *mouse) {
    if (!mouse || !mouse.mouseInput) return;
    mouse.handlerQueue = dispatch_get_main_queue();
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *input, float deltaX, float deltaY) {
        (void)input;
        if (!gPointerLocked || gMenuOpen) return;
        gMouseAccumX += deltaX;
        gMouseAccumY += deltaY;
    };
    if (mouse.mouseInput.leftButton) {
        mouse.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *btn, float value, BOOL pressed) {
            (void)btn; (void)value;
            ArkKBM_handleInputCode(kArkBindMouseLeft, pressed);
        };
    }
    if (mouse.mouseInput.rightButton) {
        mouse.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *btn, float value, BOOL pressed) {
            (void)btn; (void)value;
            ArkKBM_handleInputCode(kArkBindMouseRight, pressed);
        };
    }
    if (mouse.mouseInput.middleButton) {
        mouse.mouseInput.middleButton.pressedChangedHandler = ^(GCControllerButtonInput *btn, float value, BOOL pressed) {
            (void)btn; (void)value;
            ArkKBM_handleInputCode(kArkBindMouseMiddle, pressed);
        };
    }
}

// =====================================================================
//  Interface Overlay (style KeyboardRemap sombre / violet)
// =====================================================================

@interface ArkKBMBindCell : UITableViewCell
@property (nonatomic, strong) UILabel  *actionLabel;
@property (nonatomic, strong) UILabel  *keyBadge;
@property (nonatomic, strong) UIButton *inputBtn;
@property (nonatomic, strong) UIButton *resetBtn;
@property (nonatomic, copy)   void (^onInputTap)(void);
@property (nonatomic, copy)   void (^onResetTap)(void);
@end

@implementation ArkKBMBindCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];

        _actionLabel = [[UILabel alloc] init];
        _actionLabel.textColor = [UIColor whiteColor];
        _actionLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _actionLabel.adjustsFontSizeToFitWidth = YES;
        _actionLabel.minimumScaleFactor = 0.75;
        [self.contentView addSubview:_actionLabel];

        _keyBadge = [[UILabel alloc] init];
        _keyBadge.textColor = [UIColor whiteColor];
        _keyBadge.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
        _keyBadge.textAlignment = NSTextAlignmentCenter;
        _keyBadge.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        _keyBadge.layer.cornerRadius = 5.0;
        _keyBadge.layer.masksToBounds = YES;
        [self.contentView addSubview:_keyBadge];

        _inputBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        [_inputBtn setTitle:@"Input" forState:UIControlStateNormal];
        [_inputBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _inputBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
        _inputBtn.backgroundColor = ArkColorButton();
        _inputBtn.layer.cornerRadius = 5.0;
        _inputBtn.layer.borderWidth = 1.0;
        _inputBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
        [_inputBtn addTarget:self action:@selector(handleInputTap) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_inputBtn];

        _resetBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        [_resetBtn setTitle:@"Reset" forState:UIControlStateNormal];
        [_resetBtn setTitleColor:ArkColorTextMuted() forState:UIControlStateNormal];
        _resetBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        _resetBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
        _resetBtn.layer.cornerRadius = 5.0;
        _resetBtn.layer.borderWidth = 1.0;
        _resetBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        [_resetBtn addTarget:self action:@selector(handleResetTap) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_resetBtn];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    CGFloat pad = 8.0;
    CGFloat resetW = 56.0;
    CGFloat inputW = 58.0;
    CGFloat badgeW = (w > 430.0) ? 104.0 : 80.0;
    CGFloat btnH = 28.0;
    CGFloat btnY = (h - btnH) * 0.5;

    CGFloat resetX = w - pad - resetW;
    CGFloat inputX = resetX - 6.0 - inputW;
    CGFloat badgeX = inputX - 10.0 - badgeW;
    CGFloat labelW = badgeX - pad - 8.0;
    if (labelW < 60.0) labelW = 60.0;

    self.actionLabel.frame = CGRectMake(pad, 0.0, labelW, h);
    self.keyBadge.frame    = CGRectMake(badgeX, btnY, badgeW, btnH);
    self.inputBtn.frame    = CGRectMake(inputX, btnY, inputW, btnH);
    self.resetBtn.frame    = CGRectMake(resetX, btnY, resetW, btnH);
}

- (void)handleInputTap {
    if (self.onInputTap) self.onInputTap();
}

- (void)handleResetTap {
    if (self.onResetTap) self.onResetTap();
}

@end

@interface ArkKBMOverlayVC : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UIButton     *floatingBtn;
@property (nonatomic, assign) CGPoint       floatingCenterRatio;
@property (nonatomic, assign) BOOL          floatingPosInitialized;

@property (nonatomic, strong) UIView       *backdropView;
@property (nonatomic, strong) UIView       *panelView;
@property (nonatomic, strong) UIView       *sidebarView;
@property (nonatomic, strong) UILabel      *titleLabel;
@property (nonatomic, strong) UIButton     *tabKeybindsBtn;
@property (nonatomic, strong) UIButton     *tabSettingsBtn;
@property (nonatomic, assign) NSInteger     activeTab; // 0 = Keybinds, 1 = Réglages

@property (nonatomic, strong) UIView       *keybindsContainer;
@property (nonatomic, strong) UILabel      *hintLabel;
@property (nonatomic, strong) UIView       *headerRow;
@property (nonatomic, strong) UILabel      *colActionLabel;
@property (nonatomic, strong) UILabel      *colKeyLabel;
@property (nonatomic, strong) UITableView  *tableView;
@property (nonatomic, strong) UIButton     *resetAllBtn;
@property (nonatomic, strong) UIButton     *closeBtn;

@property (nonatomic, strong) UIScrollView *settingsScroll;
@property (nonatomic, strong) UILabel      *statusLabel;
@property (nonatomic, strong) UILabel      *sensTitleLabel;
@property (nonatomic, strong) UISlider     *sensSlider;
@property (nonatomic, strong) UILabel      *dzTitleLabel;
@property (nonatomic, strong) UISlider     *dzSlider;
@property (nonatomic, strong) UILabel      *invLabel;
@property (nonatomic, strong) UISwitch     *invSwitch;
@property (nonatomic, strong) UILabel      *qwertzLabel;
@property (nonatomic, strong) UISwitch     *qwertzSwitch;
@property (nonatomic, strong) UILabel      *cbLabel;
@property (nonatomic, strong) UISwitch     *cbSwitch;
@property (nonatomic, strong) UILabel      *settingsNoteLabel;

- (void)refreshUI;
- (BOOL)pointInsideInteractiveUI:(CGPoint)point;
@end

@implementation ArkKBMOverlayVC

- (BOOL)prefersPointerLocked {
    return NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.activeTab = 0;
    self.floatingCenterRatio = CGPointMake(0.95, 0.14);

    // Voile de fond (visible uniquement menu ouvert)
    _backdropView = [[UIView alloc] init];
    _backdropView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    _backdropView.hidden = YES;
    [self.view addSubview:_backdropView];

    // Panneau principal (style ARENA sombre + bordure violette)
    _panelView = [[UIView alloc] init];
    _panelView.backgroundColor = ArkColorBgPanel();
    _panelView.layer.cornerRadius = 12.0;
    _panelView.layer.borderWidth = 1.5;
    _panelView.layer.borderColor = ArkColorAccent().CGColor;
    _panelView.layer.masksToBounds = YES;
    _panelView.hidden = YES;
    [self.view addSubview:_panelView];

    // Barre latérale
    _sidebarView = [[UIView alloc] init];
    _sidebarView.backgroundColor = ArkColorSidebar();
    [_panelView addSubview:_sidebarView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.text = @"ARK KBM";
    _titleLabel.textColor = [UIColor whiteColor];
    _titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightBold];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    [_sidebarView addSubview:_titleLabel];

    _tabKeybindsBtn = [self makeTabButton:@"KeyboardRemap" tag:0];
    _tabSettingsBtn = [self makeTabButton:@"Réglages" tag:1];
    [_sidebarView addSubview:_tabKeybindsBtn];
    [_sidebarView addSubview:_tabSettingsBtn];

    // Bouton bas droit "Fermer" et "Tout réinitialiser" partagés
    _resetAllBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [_resetAllBtn setTitle:@"Tout reset" forState:UIControlStateNormal];
    [_resetAllBtn setTitleColor:ArkColorTextMuted() forState:UIControlStateNormal];
    _resetAllBtn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    _resetAllBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    _resetAllBtn.layer.cornerRadius = 6.0;
    [_resetAllBtn addTarget:self action:@selector(handleResetAll) forControlEvents:UIControlEventTouchUpInside];
    [_panelView addSubview:_resetAllBtn];

    _closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [_closeBtn setTitle:@"Fermer" forState:UIControlStateNormal];
    [_closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _closeBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _closeBtn.backgroundColor = ArkColorAccent();
    _closeBtn.layer.cornerRadius = 6.0;
    [_closeBtn addTarget:self action:@selector(handleCloseMenu) forControlEvents:UIControlEventTouchUpInside];
    [_panelView addSubview:_closeBtn];

    // Onglet 0 : KeyboardRemap
    _keybindsContainer = [[UIView alloc] init];
    [_panelView addSubview:_keybindsContainer];

    _hintLabel = [[UILabel alloc] init];
    _hintLabel.textColor = ArkColorTextMuted();
    _hintLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
    _hintLabel.numberOfLines = 2;
    [_keybindsContainer addSubview:_hintLabel];

    _headerRow = [[UIView alloc] init];
    _headerRow.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    [_keybindsContainer addSubview:_headerRow];

    _colActionLabel = [[UILabel alloc] init];
    _colActionLabel.text = @"Remap Keybinds";
    _colActionLabel.textColor = [UIColor whiteColor];
    _colActionLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
    [_headerRow addSubview:_colActionLabel];

    _colKeyLabel = [[UILabel alloc] init];
    _colKeyLabel.text = @"Touche";
    _colKeyLabel.textColor = ArkColorTextMuted();
    _colKeyLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    _colKeyLabel.textAlignment = NSTextAlignmentCenter;
    [_headerRow addSubview:_colKeyLabel];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    _tableView.rowHeight = 44.0;
    _tableView.tableFooterView = [[UIView alloc] init];
    [_tableView registerClass:[ArkKBMBindCell class] forCellReuseIdentifier:@"ArkBindCell"];
    [_keybindsContainer addSubview:_tableView];

    // Onglet 1 : Réglages & diagnostic
    _settingsScroll = [[UIScrollView alloc] init];
    _settingsScroll.hidden = YES;
    [_panelView addSubview:_settingsScroll];

    _statusLabel = [[UILabel alloc] init];
    _statusLabel.textColor = [UIColor whiteColor];
    _statusLabel.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightMedium];
    _statusLabel.numberOfLines = 0;
    _statusLabel.backgroundColor = ArkColorAccentSoft();
    _statusLabel.layer.cornerRadius = 8.0;
    _statusLabel.layer.masksToBounds = YES;
    [_settingsScroll addSubview:_statusLabel];

    _sensTitleLabel = [self makeSettingLabel];
    [_settingsScroll addSubview:_sensTitleLabel];
    _sensSlider = [[UISlider alloc] init];
    _sensSlider.minimumValue = 0.005f;
    _sensSlider.maximumValue = 0.250f;
    _sensSlider.minimumTrackTintColor = ArkColorAccent();
    [_sensSlider addTarget:self action:@selector(handleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_settingsScroll addSubview:_sensSlider];

    _dzTitleLabel = [self makeSettingLabel];
    [_settingsScroll addSubview:_dzTitleLabel];
    _dzSlider = [[UISlider alloc] init];
    _dzSlider.minimumValue = 0.0f;
    _dzSlider.maximumValue = 0.35f;
    _dzSlider.minimumTrackTintColor = ArkColorAccent();
    [_dzSlider addTarget:self action:@selector(handleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_settingsScroll addSubview:_dzSlider];

    _invLabel = [self makeSettingLabel];
    _invLabel.text = @"Inverser l'axe Y souris (haut/bas)";
    [_settingsScroll addSubview:_invLabel];
    _invSwitch = [self makeSwitch];
    [_settingsScroll addSubview:_invSwitch];

    _qwertzLabel = [self makeSettingLabel];
    _qwertzLabel.text = @"Affichage clavier QWERTZ (Y ↔ Z)";
    [_settingsScroll addSubview:_qwertzLabel];
    _qwertzSwitch = [self makeSwitch];
    [_settingsScroll addSubview:_qwertzSwitch];

    _cbLabel = [self makeSettingLabel];
    _cbLabel.text = @"Callbacks manuels (désactiver si double appui)";
    [_settingsScroll addSubview:_cbLabel];
    _cbSwitch = [self makeSwitch];
    [_settingsScroll addSubview:_cbSwitch];

    _settingsNoteLabel = [[UILabel alloc] init];
    _settingsNoteLabel.textColor = ArkColorTextMuted();
    _settingsNoteLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _settingsNoteLabel.numberOfLines = 0;
    _settingsNoteLabel.text = @"Note : Ce module pilote la manette virtuelle officielle (GameController). Les raccourcis internes d'ARK absents d'une manette (Drop/Transfer All, barre 1–0, sifflets) ne sont pas exposés par l'API manette.";
    [_settingsScroll addSubview:_settingsNoteLabel];

    // Bouton flottant déplaçable ("KB")
    _floatingBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    [_floatingBtn setTitle:@"KB" forState:UIControlStateNormal];
    [_floatingBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _floatingBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    _floatingBtn.backgroundColor = [UIColor colorWithRed:0.09f green:0.09f blue:0.13f alpha:0.82f];
    _floatingBtn.layer.cornerRadius = 21.0;
    _floatingBtn.layer.borderWidth = 1.5;
    _floatingBtn.layer.borderColor = ArkColorAccent().CGColor;
    _floatingBtn.frame = CGRectMake(0.0, 0.0, 42.0, 42.0);
    [_floatingBtn addTarget:self action:@selector(handleFloatingTap) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleFloatingPan:)];
    [_floatingBtn addGestureRecognizer:pan];
    [self.view addSubview:_floatingBtn];

    [self refreshUI];
}

- (UIButton *)makeTabButton:(NSString *)title tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    b.layer.cornerRadius = 6.0;
    b.layer.borderWidth = 1.2;
    [b addTarget:self action:@selector(handleTabTap:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UILabel *)makeSettingLabel {
    UILabel *l = [[UILabel alloc] init];
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    l.numberOfLines = 2;
    return l;
}

- (UISwitch *)makeSwitch {
    UISwitch *s = [[UISwitch alloc] init];
    s.onTintColor = ArkColorAccent();
    [s addTarget:self action:@selector(handleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    return s;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;

    // Position bouton flottant
    CGFloat bx = bounds.size.width * self.floatingCenterRatio.x;
    CGFloat by = bounds.size.height * self.floatingCenterRatio.y;
    CGFloat minX = safe.left + 26.0;
    CGFloat maxX = bounds.size.width - safe.right - 26.0;
    CGFloat minY = safe.top + 26.0;
    CGFloat maxY = bounds.size.height - safe.bottom - 26.0;
    if (maxX < minX) maxX = minX;
    if (maxY < minY) maxY = minY;
    bx = ArkKBM_clamp((float)bx, (float)minX, (float)maxX);
    by = ArkKBM_clamp((float)by, (float)minY, (float)maxY);
    self.floatingBtn.center = CGPointMake(bx, by);
    self.floatingPosInitialized = YES;

    self.backdropView.frame = bounds;

    // Taille panneau adaptative
    CGFloat availW = bounds.size.width - safe.left - safe.right - 28.0;
    CGFloat availH = bounds.size.height - safe.top - safe.bottom - 28.0;
    CGFloat panelW = availW < 760.0 ? availW : 760.0;
    CGFloat panelH = availH < 520.0 ? availH : 520.0;
    if (panelW < 300.0) panelW = 300.0;
    if (panelH < 260.0) panelH = 260.0;

    self.panelView.frame = CGRectMake(
        safe.left + (bounds.size.width - safe.left - safe.right - panelW) * 0.5,
        safe.top + (bounds.size.height - safe.top - safe.bottom - panelH) * 0.5,
        panelW,
        panelH
    );

    CGFloat sideW = (panelW > 520.0) ? 148.0 : 118.0;
    self.sidebarView.frame = CGRectMake(0.0, 0.0, sideW, panelH);
    self.titleLabel.frame = CGRectMake(8.0, 14.0, sideW - 16.0, 24.0);
    self.tabKeybindsBtn.frame = CGRectMake(10.0, 54.0, sideW - 20.0, 36.0);
    self.tabSettingsBtn.frame = CGRectMake(10.0, 98.0, sideW - 20.0, 36.0);

    CGFloat contentX = sideW + 12.0;
    CGFloat contentW = panelW - contentX - 12.0;
    CGFloat footerH = 44.0;

    self.closeBtn.frame = CGRectMake(panelW - 12.0 - 94.0, panelH - 36.0, 94.0, 28.0);
    self.resetAllBtn.frame = CGRectMake(contentX, panelH - 36.0, 98.0, 28.0);

    // Onglet Keybinds
    self.keybindsContainer.frame = CGRectMake(contentX, 10.0, contentW, panelH - 10.0 - footerH);
    CGFloat kcH = self.keybindsContainer.bounds.size.height;
    self.hintLabel.frame = CGRectMake(0.0, 0.0, contentW, 30.0);
    self.headerRow.frame = CGRectMake(0.0, 34.0, contentW, 28.0);
    CGFloat badgeW = (contentW > 430.0) ? 104.0 : 80.0;
    CGFloat badgeX = contentW - 8.0 - 56.0 - 6.0 - 58.0 - 10.0 - badgeW;
    self.colActionLabel.frame = CGRectMake(8.0, 0.0, badgeX - 12.0, 28.0);
    self.colKeyLabel.frame    = CGRectMake(badgeX, 0.0, badgeW, 28.0);
    self.tableView.frame      = CGRectMake(0.0, 62.0, contentW, kcH - 62.0);

    // Onglet Réglages
    self.settingsScroll.frame = CGRectMake(contentX, 10.0, contentW, panelH - 10.0 - footerH);
    CGFloat y = 6.0;
    self.statusLabel.frame = CGRectMake(0.0, y, contentW, 64.0);
    y += 78.0;

    self.sensTitleLabel.frame = CGRectMake(0.0, y, contentW, 22.0);
    y += 24.0;
    self.sensSlider.frame = CGRectMake(0.0, y, contentW, 32.0);
    y += 42.0;

    self.dzTitleLabel.frame = CGRectMake(0.0, y, contentW, 22.0);
    y += 24.0;
    self.dzSlider.frame = CGRectMake(0.0, y, contentW, 32.0);
    y += 46.0;

    self.invLabel.frame  = CGRectMake(0.0, y, contentW - 60.0, 34.0);
    self.invSwitch.center = CGPointMake(contentW - 26.0, y + 17.0);
    y += 46.0;

    self.qwertzLabel.frame  = CGRectMake(0.0, y, contentW - 60.0, 34.0);
    self.qwertzSwitch.center = CGPointMake(contentW - 26.0, y + 17.0);
    y += 46.0;

    self.cbLabel.frame  = CGRectMake(0.0, y, contentW - 60.0, 38.0);
    self.cbSwitch.center = CGPointMake(contentW - 26.0, y + 19.0);
    y += 52.0;

    self.settingsNoteLabel.frame = CGRectMake(0.0, y, contentW, 66.0);
    y += 76.0;

    self.settingsScroll.contentSize = CGSizeMake(contentW, y);
}

- (BOOL)pointInsideInteractiveUI:(CGPoint)point {
    if (gMenuOpen) return YES;
    CGRect expandedBtn = CGRectInset(self.floatingBtn.frame, -6.0, -6.0);
    return CGRectContainsPoint(expandedBtn, point);
}

- (void)refreshUI {
    self.backdropView.hidden = !gMenuOpen;
    self.panelView.hidden = !gMenuOpen;

    BOOL lockActive = gPointerLocked && !gMenuOpen;
    self.floatingBtn.layer.borderColor = lockActive
        ? [UIColor colorWithRed:0.22f green:0.85f blue:0.48f alpha:1.0f].CGColor
        : ArkColorAccent().CGColor;
    [self.floatingBtn setTitle:(lockActive ? @"ON" : @"KB") forState:UIControlStateNormal];

    BOOL isKB = (self.activeTab == 0);
    self.keybindsContainer.hidden = !isKB;
    self.settingsScroll.hidden = isKB;

    self.tabKeybindsBtn.backgroundColor = isKB ? ArkColorAccentSoft() : [UIColor clearColor];
    self.tabKeybindsBtn.layer.borderColor = isKB ? ArkColorAccent().CGColor : [UIColor clearColor].CGColor;
    self.tabSettingsBtn.backgroundColor = !isKB ? ArkColorAccentSoft() : [UIColor clearColor];
    self.tabSettingsBtn.layer.borderColor = !isKB ? ArkColorAccent().CGColor : [UIColor clearColor].CGColor;

    if (gCapturingIndex >= 0) {
        self.hintLabel.textColor = [UIColor colorWithRed:0.84f green:0.65f blue:1.0f alpha:1.0f];
        self.hintLabel.text = [NSString stringWithFormat:@"Écoute en cours pour « %s » : appuie sur une touche ou un clic souris (reclique sur Annul. pour annuler).", kArkActions[gCapturingIndex].label];
    } else {
        self.hintLabel.textColor = ArkColorTextMuted();
        self.hintLabel.text = @"Appuie sur Input puis sur une touche/clic souris. Les réglages sont sauvegardés automatiquement sur l'iPad.";
    }

    NSString *kbState = ([GCKeyboard coalescedKeyboard] != nil) ? @"Connecté" : @"Aucun";
    NSString *msState = ([GCMouse mice].count > 0) ? [NSString stringWithFormat:@"%lu", (unsigned long)[GCMouse mice].count] : @"0";
    self.statusLabel.text = [NSString stringWithFormat:@"  Clavier : %@   |   Souris : %@\n  Verrou caméra : %@   |   Dernière entrée : %@",
                             kbState, msState, (gPointerLocked ? @"ON" : @"OFF"), gLastInputText];

    self.sensSlider.value = gMouseSensitivity;
    self.sensTitleLabel.text = [NSString stringWithFormat:@"Sensibilité souris : %.3f", gMouseSensitivity];

    self.dzSlider.value = gMouseDeadzone;
    self.dzTitleLabel.text = [NSString stringWithFormat:@"Zone morte radiale UE4 : %.2f", gMouseDeadzone];

    self.invSwitch.on = gInvertMouseY;
    self.qwertzSwitch.on = gQwertzLabels;
    self.cbSwitch.on = gManualCallbacks;

    [self.tableView reloadData];
}

// --- Actions UI ---
- (void)handleFloatingTap {
    ArkKBM_setMenuOpen(!gMenuOpen);
}

- (void)handleFloatingPan:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.view];
    [pan setTranslation:CGPointZero inView:self.view];
    CGPoint c = self.floatingBtn.center;
    c.x += delta.x;
    c.y += delta.y;

    CGRect bounds = self.view.bounds;
    if (bounds.size.width > 1.0 && bounds.size.height > 1.0) {
        self.floatingCenterRatio = CGPointMake(
            ArkKBM_clamp((float)(c.x / bounds.size.width), 0.03f, 0.97f),
            ArkKBM_clamp((float)(c.y / bounds.size.height), 0.05f, 0.95f)
        );
    }
    [self.view setNeedsLayout];
}

- (void)handleTabTap:(UIButton *)sender {
    gCapturingIndex = -1;
    self.activeTab = sender.tag;
    [self refreshUI];
}

- (void)handleCloseMenu {
    ArkKBM_setMenuOpen(NO);
}

- (void)handleResetAll {
    gCapturingIndex = -1;
    ArkKBM_resetAllBindsToDefault();
}

- (void)handleSliderChanged:(UISlider *)sender {
    if (sender == self.sensSlider) {
        gMouseSensitivity = sender.value;
        self.sensTitleLabel.text = [NSString stringWithFormat:@"Sensibilité souris : %.3f", gMouseSensitivity];
    } else if (sender == self.dzSlider) {
        gMouseDeadzone = sender.value;
        self.dzTitleLabel.text = [NSString stringWithFormat:@"Zone morte radiale UE4 : %.2f", gMouseDeadzone];
    }
    ArkKBM_saveSettings();
}

- (void)handleSwitchChanged:(UISwitch *)sender {
    if (sender == self.invSwitch) {
        gInvertMouseY = sender.on;
    } else if (sender == self.qwertzSwitch) {
        gQwertzLabels = sender.on;
    } else if (sender == self.cbSwitch) {
        gManualCallbacks = sender.on;
    }
    ArkKBM_saveSettings();
    [self refreshUI];
}

// --- UITableViewDataSource ---
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return ArkActionCount;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ArkKBMBindCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ArkBindCell" forIndexPath:indexPath];
    NSInteger row = indexPath.row;
    BOOL capturing = (gCapturingIndex == row);

    cell.contentView.backgroundColor = (row % 2 == 0) ? ArkColorRowAlt() : [UIColor clearColor];
    cell.actionLabel.text = [NSString stringWithUTF8String:kArkActions[row].label];
    cell.keyBadge.text = capturing ? @"..." : ArkKBM_keyDisplayName(gBinds[row]);
    cell.keyBadge.backgroundColor = capturing ? ArkColorAccentSoft() : [UIColor colorWithWhite:1.0 alpha:0.08];
    cell.keyBadge.layer.borderWidth = capturing ? 1.0 : 0.0;
    cell.keyBadge.layer.borderColor = ArkColorAccent().CGColor;

    [cell.inputBtn setTitle:(capturing ? @"Annul." : @"Input") forState:UIControlStateNormal];
    cell.inputBtn.backgroundColor = capturing ? ArkColorAccent() : ArkColorButton();

    cell.onInputTap = ^{
        if (gCapturingIndex == row) {
            gCapturingIndex = -1;
        } else {
            gCapturingIndex = row;
            gCaptureStartTime = CACurrentMediaTime();
        }
        ArkKBM_refreshOverlayUI();
    };
    cell.onResetTap = ^{
        if (gCapturingIndex == row) gCapturingIndex = -1;
        gBinds[row] = ArkKBM_defaultBindForAction((ArkKBMActionID)row);
        ArkKBM_saveBind(row);
        ArkKBM_refreshOverlayUI();
    };

    return cell;
}

@end

@interface ArkKBMPassthroughWindow : UIWindow
@end

@implementation ArkKBMPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (gOverlayVC && ![gOverlayVC pointInsideInteractiveUI:point]) {
        return nil; // Laisse passer 100 % des touchers au jeu
    }
    return [super hitTest:point withEvent:event];
}
@end

static void ArkKBM_refreshOverlayUI(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gOverlayVC) {
            [gOverlayVC refreshUI];
        }
    });
}

static void ArkKBM_setMenuOpen(BOOL open) {
    gMenuOpen = open;
    gCapturingIndex = -1;
    if (open) {
        gPointerLocked = NO;
        ArkKBM_resetAllInputs();
    }
    ArkKBM_updatePointerLock();
}

static void ArkKBM_ensureOverlayWindow(void) {
    if (gOverlayWindow) return;
    UIWindowScene *targetScene = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            targetScene = ws;
            break;
        }
        if (!targetScene) targetScene = ws;
    }
    if (!targetScene) return;

    gOverlayVC = [[ArkKBMOverlayVC alloc] init];
    gOverlayWindow = [[ArkKBMPassthroughWindow alloc] initWithWindowScene:targetScene];
    gOverlayWindow.windowLevel = UIWindowLevelAlert + 1.0;
    gOverlayWindow.backgroundColor = [UIColor clearColor];
    gOverlayWindow.rootViewController = gOverlayVC;
    gOverlayWindow.hidden = NO;
}

// --- Swizzling GCController ---
static NSArray<GCController *> *ArkKBM_controllers(id self, SEL _cmd) {
    NSArray<GCController *> *orig = gOrigControllers ? gOrigControllers(self, _cmd) : @[];
    if (!gVirtualController || [orig containsObject:gVirtualController]) {
        return orig;
    }
    NSMutableArray<GCController *> *list = [NSMutableArray arrayWithArray:orig];
    [list addObject:gVirtualController];
    return [list copy];
}

static GCController *ArkKBM_current(id self, SEL _cmd) {
    GCController *orig = gOrigCurrent ? gOrigCurrent(self, _cmd) : nil;
    return orig ? orig : gVirtualController;
}

// --- Initialisation ---
static void ArkKBM_setupAfterLaunch(void) {
    if (gStarted) {
        ArkKBM_ensureOverlayWindow();
        return;
    }
    gStarted = YES;

    ArkKBM_loadConfig();

    gVirtualController = [GCController controllerWithExtendedGamepad];
    if (gVirtualController) {
        gVirtualController.playerIndex = GCControllerPlayerIndex1;
        [[NSNotificationCenter defaultCenter] postNotificationName:GCControllerDidConnectNotification
                                                            object:gVirtualController];
    }

    if ([GCKeyboard coalescedKeyboard]) {
        ArkKBM_attachKeyboard([GCKeyboard coalescedKeyboard]);
    }
    for (GCMouse *mouse in [GCMouse mice]) {
        ArkKBM_attachMouse(mouse);
    }

    ArkKBM_ensureOverlayWindow();

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:GCKeyboardDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        ArkKBM_attachKeyboard(note.object);
        ArkKBM_refreshOverlayUI();
    }];
    [nc addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        ArkKBM_resetAllInputs();
        ArkKBM_refreshOverlayUI();
    }];
    [nc addObserverForName:GCMouseDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        ArkKBM_attachMouse(note.object);
        ArkKBM_refreshOverlayUI();
    }];
    [nc addObserverForName:GCMouseDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        gMouseAccumX = 0.0f;
        gMouseAccumY = 0.0f;
        gActionPressed[ArkActionR2] = NO;
        gActionPressed[ArkActionL2] = NO;
        ArkKBM_refreshOverlayUI();
    }];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        gCapturingIndex = -1;
        gPointerLocked = NO;
        ArkKBM_resetAllInputs();
        ArkKBM_updatePointerLock();
    }];

    gTickTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0)
                                        repeats:YES
                                          block:^(NSTimer * _Nonnull t) {
        (void)t;
        ArkKBM_tick();
    }];
    [[NSRunLoop mainRunLoop] addTimer:gTickTimer forMode:NSRunLoopCommonModes];
}

__attribute__((constructor))
static void ArkKBM_init(void) {
    ArkKBM_hookVCClass([UIViewController class]);

    Method mControllers = class_getClassMethod([GCController class], @selector(controllers));
    if (mControllers) {
        gOrigControllers = (NSArray<GCController *> *(*)(id, SEL))method_getImplementation(mControllers);
        method_setImplementation(mControllers, (IMP)ArkKBM_controllers);
    }
    Method mCurrent = class_getClassMethod([GCController class], @selector(current));
    if (mCurrent) {
        gOrigCurrent = (GCController *(*)(id, SEL))method_getImplementation(mCurrent);
        method_setImplementation(mCurrent, (IMP)ArkKBM_current);
    }

    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        (void)note;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                ArkKBM_setupAfterLaunch();
            });
        });
    }];
}
