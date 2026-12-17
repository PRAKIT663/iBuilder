// Host adapter for the 0.2.2 app shim. Layout callers run on UIKit's main thread.
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import "DmLayout.h"
#include <stdatomic.h>
static CAMetalLayer *layer;
static _Atomic(int) external;
static __weak UIView *currentPad;
static double cached[6];
static BOOL cachedLayout;
static _Atomic(int) fillPicture;
extern bool dm_pad_tap(void);
extern bool dm_pad_tap_offered(void);
extern void dm_pad_tap_set(bool);
bool dm_pad_layout_offered(int32_t mode) {
    return mode==1 || (mode==2 && dm_pad_tap_offered());
}
int32_t dm_pad_layout(void) { return dm_pad_tap() ? 2 : 1; }
void dm_pad_layout_set(int32_t mode) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ dm_pad_layout_set(mode); });
        return;
    }
    if (dm_pad_layout_offered(mode)) dm_pad_tap_set(mode==2);
}

void dm_front_set_layer(void *value) {
    @synchronized ([CAMetalLayer class]) { layer = (__bridge CAMetalLayer *)value; }
}
void *front_metal_layer(void) {
    @synchronized ([CAMetalLayer class]) { return (__bridge void *)layer; }
}
void *dm_front_pad_create(double w,double h) {
    if (!NSThread.isMainThread || !(w>0 && h>0)) return NULL;
    UIView *pad=dm_gamepad_view(CGRectMake(0,0,w,h));
    const char *fit=getenv("DM_PICTURE_FIT");
    atomic_store(&fillPicture,fit && strcmp(fit,"fill")==0);
    currentPad=pad;
    cachedLayout=NO;
    return (__bridge_retained void *)pad;
}
static void arrange(UIView *pad, CGRect b, DmLayout l) {
    pad.frame=b;
    dm_gamepad_arrange(pad,l);
    [pad setNeedsLayout];
}
void dm_front_pad_layout(void *value,double w,double h,double t,double l,double b,double r,double *out) {
    CGRect bounds=CGRectMake(0,0,w,h);
    UIEdgeInsets insets=dm_game_safe_insets(bounds,UIEdgeInsetsMake(t,l,b,r),NO);
    DmLayout layout=dm_layout(bounds,insets,NO,CGRectZero,16.0/9.0);
    if (atomic_load(&fillPicture) && !atomic_load(&external) && !layout.separated && w>h && h>0) {
        double width=MAX(w,h*16.0/9.0), height=width*9.0/16.0;
        layout.game=CGRectMake((w-width)/2,(h-height)/2,width,height);
    }
    if(out){out[0]=layout.game.origin.x;out[1]=layout.game.origin.y;out[2]=layout.game.size.width;out[3]=layout.game.size.height;}
    if (!value || !NSThread.isMainThread) return;
    currentPad=(__bridge UIView *)value;
    double v[]={w,h,t,l,b,r};
    memcpy(cached,v,sizeof cached); cachedLayout=YES;
    arrange(currentPad,bounds,atomic_load(&external)?dm_layout_pad_only(bounds):layout);
}
void dm_front_pad_layout_tv(void *value,double w,double h) {
    if(!value || !NSThread.isMainThread) return;
    CGRect bounds=CGRectMake(0,0,w,h);
    currentPad=(__bridge UIView *)value;
    arrange(currentPad,bounds,dm_layout_pad_only(bounds));
}
void dm_front_tv_attached(int on) {
    atomic_store(&external,!!on);
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *pad=currentPad;
        if(!pad) return;
        void *p=(__bridge void *)pad;
        if(atomic_load(&external)) dm_front_pad_layout_tv(p,pad.bounds.size.width,pad.bounds.size.height);
        else if(cachedLayout) dm_front_pad_layout(p,cached[0],cached[1],cached[2],cached[3],cached[4],cached[5],NULL);
        dm_gamepad_opmode_changed();
    });
}

void dm_front_set_picture_fit(int32_t fill) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ dm_front_set_picture_fit(fill); });
        return;
    }
    atomic_store(&fillPicture,!!fill);
    UIView *pad=currentPad;
    if (!pad || !cachedLayout || atomic_load(&external)) return;
    double frame[4];
    dm_front_pad_layout((__bridge void *)pad,cached[0],cached[1],cached[2],cached[3],cached[4],cached[5],frame);
    CAMetalLayer *target;
    @synchronized ([CAMetalLayer class]) { target=layer; }
    if (!target || !target.superlayer || frame[2]<=0 || frame[3]<=0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    target.frame=CGRectMake(frame[0],frame[1],frame[2],frame[3]);
    [CATransaction commit];
}
