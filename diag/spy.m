#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <dlfcn.h>
void spy(void){
  void*h=dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",RTLD_NOW);
  void(*reg)(dispatch_queue_t)=dlsym(h,"MRMediaRemoteRegisterForNowPlayingNotifications");
  void(*isp)(dispatch_queue_t,void(^)(BOOL))=dlsym(h,"MRMediaRemoteGetNowPlayingApplicationIsPlaying");
  [[NSNotificationCenter defaultCenter] addObserverForName:nil object:nil queue:nil usingBlock:^(NSNotification*x){
    if(![x.name containsString:@"NowPlaying"]&&![x.name containsString:@"MediaRemote"])return;
    NSMutableString*s=[NSMutableString string];for(id k in x.userInfo)[s appendFormat:@" %@=%.90s",k,[[x.userInfo[k] description] UTF8String]];
    isp(dispatch_get_global_queue(0,0),^(BOOL p){fprintf(stderr,"%.1f SPY %s | asked:isPlaying=%d |%s\n",[NSDate date].timeIntervalSince1970,x.name.UTF8String,p,s.UTF8String);});}];
  reg(dispatch_get_main_queue());
  [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:28]];
}
