// Experimental 0.2.2 adapters. Link dm/host/main.c with -Dmain=dm_main.
#import <UIKit/UIKit.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <stdio.h>
#include <strings.h>
#include "game_profile.h"
static int matchesStormProfile(const char *profile) {
    FILE *f=fopen(profile,"r");
    if(!f) return 0;
    char *line=NULL; size_t cap=0; int ok=0;
    while(getline(&line,&cap,f)>=0){
        if(strncmp(line,"title_id\t",9)) continue;
        line[strcspn(line,"\r\n")]=0;
        ok=!strcasecmp(line+9,"01006CF00CF60000") && !strcasecmp(line+9,DM_GAME_ID);
        break;
    }
    free(line); fclose(f); return ok;
}
#include <pthread.h>
#include <sys/stat.h>
extern int dm_main(int argc,char **argv);
extern void mtl_low_latency_set(int);
extern int mtl_low_latency_on(void);
extern void mtl_present_sharp_milli_set(int);
extern int mtl_present_sharp_milli_get(void);
static pthread_mutex_t launchLock=PTHREAD_MUTEX_INITIALIZER;
int dm_host_probe_boot(const char *patched,const char *modules,const char *profile) {
    struct stat info;
    if(!patched || !modules || !profile || !*patched || !*profile) return EINVAL;
    if(stat(patched,&info) || !S_ISDIR(info.st_mode)) return ENOTDIR;
    if(stat(profile,&info) || !S_ISREG(info.st_mode)) return ENOENT;
    if(!matchesStormProfile(profile)) return EINVAL;
    if(pthread_mutex_trylock(&launchLock)) return EBUSY;
    char *dir=strdup(patched), *buf=strdup(modules);
    const char *prev=getenv("DM_PROFILE");
    char *saved=prev?strdup(prev):NULL;
    int result=ENOMEM;
    if(dir && buf && (!prev || saved)){
        char name[]="dmhost";
        char *args[67]={name,dir,NULL}, *state=NULL;
        int n=2;
        for(char *m=strtok_r(buf," \t\r\n",&state);m;m=strtok_r(NULL," \t\r\n",&state)){
            if(n>=66){result=E2BIG;goto done;}
            if(strchr(m,'/') || !strcmp(m,"--") || !strcmp(m,"..")){result=EINVAL;goto done;}
            args[n++]=m;
        }
        if(n==2){result=EINVAL;goto done;}
        if(setenv("DM_PROFILE",profile,1)){result=errno;goto done;}
        result=dm_main(n,args);
        if(saved) setenv("DM_PROFILE",saved,1); else unsetenv("DM_PROFILE");
    }
done:
    free(saved); free(buf); free(dir);
    pthread_mutex_unlock(&launchLock);
    return result;
}
// A minimal runtime menu for the experimental adapter, not the complete stock menu.
void *dm_game_menu(void) {
    if(!NSThread.isMainThread) return NULL;
    UIAction *latency=[UIAction actionWithTitle:@"Low latency" image:nil identifier:nil handler:^(UIAction *a){
        int next=!mtl_low_latency_on();
        mtl_low_latency_set(next);
        a.state=mtl_low_latency_on()?UIMenuElementStateOn:UIMenuElementStateOff;
    }];
    latency.state=mtl_low_latency_on()?UIMenuElementStateOn:UIMenuElementStateOff;
    NSMutableArray *levels=[NSMutableArray array];
    for(int level=0;level<=1000;level+=250){
        UIAction *action=[UIAction actionWithTitle:[NSString stringWithFormat:@"%d%%",level/10] image:nil identifier:nil handler:^(UIAction *a){
            mtl_present_sharp_milli_set(level);
        }];
        action.state=abs(mtl_present_sharp_milli_get()-level)<125?UIMenuElementStateOn:UIMenuElementStateOff;
        [levels addObject:action];
    }
    UIMenu *sharp=[UIMenu menuWithTitle:@"Sharpness" image:nil identifier:nil options:UIMenuOptionsSingleSelection children:levels];
    UIMenu *menu=[UIMenu menuWithTitle:@"Game" children:@[latency,sharp]];
    return (__bridge_retained void *)menu;
}
