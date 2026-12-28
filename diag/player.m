#import <AppKit/AppKit.h>
#import <MediaPlayer/MediaPlayer.h>
static BOOL playing=YES; static int n=0;
static void push(BOOL setRate, BOOL setState){
  MPNowPlayingInfoCenter*c=[MPNowPlayingInfoCenter defaultCenter];
  NSMutableDictionary*d=[@{MPMediaItemPropertyTitle:@"Diag Song",MPMediaItemPropertyArtist:@"Diag",MPMediaItemPropertyPlaybackDuration:@300,MPNowPlayingInfoPropertyElapsedPlaybackTime:@(n*5)} mutableCopy];
  if(setRate) d[MPNowPlayingInfoPropertyPlaybackRate]=@(playing?1:0);
  c.nowPlayingInfo=d; if(setState) c.playbackState=playing?MPNowPlayingPlaybackStatePlaying:MPNowPlayingPlaybackStatePaused;
}
int main(void){@autoreleasepool{
  NSApplication*a=[NSApplication sharedApplication];[a setActivationPolicy:NSApplicationActivationPolicyAccessory];
  NSString*m=[[NSProcessInfo processInfo].arguments lastObject];
  MPRemoteCommandCenter*r=[MPRemoteCommandCenter sharedCommandCenter];
  void(^on)(MPRemoteCommand*,NSString*,int)=^(MPRemoteCommand*k,NSString*n2,int v){[k addTargetWithHandler:^(MPRemoteCommandEvent*e){playing=v<0?!playing:v;n++;push(YES,YES);NSLog(@"PLAYER got %@ -> %@",n2,playing?@"PLAY":@"PAUSE");return MPRemoteCommandHandlerStatusSuccess;}];};
  if(![m isEqual:@"toggleonly"]){on(r.playCommand,@"play",1);on(r.pauseCommand,@"pause",0);}
  if(![m isEqual:@"playpause"])on(r.togglePlayPauseCommand,@"toggle",-1);
  push(YES,YES); [a run];}}
