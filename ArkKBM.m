#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdlib.h>

// --- Réglages rapides ---
static const float kMouseSensitivity = 0.045f; // Augmenter si la caméra est trop lente
static const BOOL  kInvertMouseY     = NO;     // Mettre à YES si haut/bas est inversé

// --- État global ---
static GCController *gVirtualController = nil;
static NSTimer *gTickTimer = nil;
static NSMutableSet<NSString *> *gHookedVCClasses = nil;
static BOOL gPointerLocked = NO;
static BOOL gStarted = NO;

static float gMouseAccumX = 0.0f;
static float gMouseAccumY = 0.0f;

static BOOL gKeyW = NO, gKeyA = NO, gKeyS = NO, gKeyD = NO;
static BOOL gBtnSpace = NO, gBtnShift = NO, gBtnE = NO, gBtnR = NO;
static BOOL gBtnC = NO, gBtnF = NO, gBtnQ = NO, gBtnI = NO;
static BOOL gMouseLeft = NO, gMouseRight = NO;

static NSArray<GCController *> *(*gOrigControllers)(id, SEL) = NULL;
static GCController *(*gOrigCurrent)(id, SEL) = NULL;
typedef BOOL (*ArkKBM_PrefersPointerLockedFn)(id, SEL);

static inline float ArkKBM_clamp(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static void ArkKBM_setButton(GCControllerButtonInput *btn, float value) {
    if (!btn || !gVirtualController) return;
    float prevVal = btn.value;
    BOOL prevPressed = btn.isPressed;
    BOOL nowPressed = value > 0.1f;
    if (fabsf(prevVal - value) < 0.001f && prevPressed == nowPressed) {
        return;
    }
    [btn setValue:value];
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
    gKeyW = gKeyA = gKeyS = gKeyD = NO;
    gBtnSpace = gBtnShift = gBtnE = gBtnR = NO;
    gBtnC = gBtnF = gBtnQ = gBtnI = NO;
    gMouseLeft = gMouseRight = NO;

    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (!gp) return;

    ArkKBM_setStick(gp.leftThumbstick, 0.0f, 0.0f);
    ArkKBM_setStick(gp.rightThumbstick, 0.0f, 0.0f);
    ArkKBM_setButton(gp.buttonA, 0.0f);
    ArkKBM_setButton(gp.buttonB, 0.0f);
    ArkKBM_setButton(gp.buttonX, 0.0f);
    ArkKBM_setButton(gp.buttonY, 0.0f);
    ArkKBM_setButton(gp.leftShoulder, 0.0f);
    ArkKBM_setButton(gp.rightShoulder, 0.0f);
    ArkKBM_setButton(gp.leftTrigger, 0.0f);
    ArkKBM_setButton(gp.rightTrigger, 0.0f);
    ArkKBM_setButton(gp.leftThumbstickButton, 0.0f);
    ArkKBM_setButton(gp.buttonMenu, 0.0f);
}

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
        if (gPointerLocked) return YES;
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
    });
}

static void ArkKBM_tick(void) {
    GCExtendedGamepad *gp = gVirtualController.extendedGamepad;
    if (!gp || !gPointerLocked) return;

    // Stick gauche (déplacement)
    float mx = (gKeyD ? 1.0f : 0.0f) - (gKeyA ? 1.0f : 0.0f);
    float my = (gKeyW ? 1.0f : 0.0f) - (gKeyS ? 1.0f : 0.0f);
    float len = sqrtf(mx * mx + my * my);
    if (len > 1.0f) {
        mx /= len;
        my /= len;
    }
    ArkKBM_setStick(gp.leftThumbstick, mx, my);

    // Stick droit (caméra souris : remis à zéro à chaque image pour arrêter la rotation)
    float rx = ArkKBM_clamp(gMouseAccumX * kMouseSensitivity, -1.0f, 1.0f);
    float ryRaw = gMouseAccumY * kMouseSensitivity;
    if (kInvertMouseY) ryRaw = -ryRaw;
    float ry = ArkKBM_clamp(ryRaw, -1.0f, 1.0f);
    gMouseAccumX = 0.0f;
    gMouseAccumY = 0.0f;
    ArkKBM_setStick(gp.rightThumbstick, rx, ry);

    // Boutons
    ArkKBM_setButton(gp.buttonA,              gBtnSpace   ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftThumbstickButton, gBtnShift   ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonY,              gBtnE       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonX,              gBtnR       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonB,              gBtnC       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.rightShoulder,        gBtnF       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftShoulder,         gBtnQ       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.buttonMenu,           gBtnI       ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.rightTrigger,         gMouseLeft  ? 1.0f : 0.0f);
    ArkKBM_setButton(gp.leftTrigger,          gMouseRight ? 1.0f : 0.0f);
}

static void ArkKBM_attachKeyboard(GCKeyboard *kb) {
    if (!kb || !kb.keyboardInput) return;
    kb.handlerQueue = dispatch_get_main_queue();
    kb.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *input, GCControllerButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
        (void)input;
        (void)key;

        // Tab bascule toujours entre mode caméra (verrouillé) et mode curseur (menus)
        if (keyCode == GCKeyCodeTab) {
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

        // QWERTZ physique : W/A/S/D/Q/E/R/C/F/I identiques à l'US
        // (seules Y et Z sont inversées : physique Z = GCKeyCodeKeyY, physique Y = GCKeyCodeKeyZ)
        if (keyCode == GCKeyCodeKeyW)           { gKeyW     = pressed; } // QWERTZ: W
        else if (keyCode == GCKeyCodeKeyA)      { gKeyA     = pressed; } // QWERTZ: A
        else if (keyCode == GCKeyCodeKeyS)      { gKeyS     = pressed; } // QWERTZ: S
        else if (keyCode == GCKeyCodeKeyD)      { gKeyD     = pressed; } // QWERTZ: D
        else if (keyCode == GCKeyCodeSpacebar)  { gBtnSpace = pressed; } // Espace
        else if (keyCode == GCKeyCodeLeftShift) { gBtnShift = pressed; } // Shift gauche
        else if (keyCode == GCKeyCodeKeyE)      { gBtnE     = pressed; } // QWERTZ: E
        else if (keyCode == GCKeyCodeKeyR)      { gBtnR     = pressed; } // QWERTZ: R
        else if (keyCode == GCKeyCodeKeyC)      { gBtnC     = pressed; } // QWERTZ: C
        else if (keyCode == GCKeyCodeKeyF)      { gBtnF     = pressed; } // QWERTZ: F
        else if (keyCode == GCKeyCodeKeyQ)      { gBtnQ     = pressed; } // QWERTZ: Q
        else if (keyCode == GCKeyCodeKeyI)      { gBtnI     = pressed; } // QWERTZ: I
    };
}

static void ArkKBM_attachMouse(GCMouse *mouse) {
    if (!mouse || !mouse.mouseInput) return;
    mouse.handlerQueue = dispatch_get_main_queue();
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput *input, float deltaX, float deltaY) {
        (void)input;
        if (!gPointerLocked) return;
        gMouseAccumX += deltaX;
        gMouseAccumY += deltaY;
    };
    mouse.mouseInput.leftButton.pressedChangedHandler = ^(GCControllerButtonInput *btn, float value, BOOL pressed) {
        (void)btn;
        (void)value;
        if (!gPointerLocked) return;
        gMouseLeft = pressed;
    };
    if (mouse.mouseInput.rightButton) {
        mouse.mouseInput.rightButton.pressedChangedHandler = ^(GCControllerButtonInput *btn, float value, BOOL pressed) {
            (void)btn;
            (void)value;
            if (!gPointerLocked) return;
            gMouseRight = pressed;
        };
    }
}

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

static void ArkKBM_setupAfterLaunch(void) {
    if (gStarted) return;
    gStarted = YES;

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

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:GCKeyboardDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        ArkKBM_attachKeyboard(note.object);
    }];
    [nc addObserverForName:GCKeyboardDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        ArkKBM_resetAllInputs();
    }];
    [nc addObserverForName:GCMouseDidConnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        ArkKBM_attachMouse(note.object);
    }];
    [nc addObserverForName:GCMouseDidDisconnectNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        gMouseAccumX = 0.0f;
        gMouseAccumY = 0.0f;
        gMouseLeft = NO;
        gMouseRight = NO;
    }];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        (void)note;
        gPointerLocked = NO;
        ArkKBM_resetAllInputs();
        ArkKBM_updatePointerLock();
    }];

    gTickTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0)
                                        repeats:YES
                                          block:^(NSTimer * _Nonnull t) {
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
