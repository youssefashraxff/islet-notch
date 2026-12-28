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
  MPRemoteCommandCenter*r=[MPRemoteCommandCenter sharedCommandCenter];
  for(MPRemoteCommand*k in @[r.playCommand,r.pauseCommand,r.togglePlayPauseCommand])[k addTargetWithHandler:^(MPRemoteCommandEvent*e){return MPRemoteCommandHandlerStatusSuccess;}];
  push(YES,YES);
  [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer*t){playing=!playing;n++;push(YES,YES);NSLog(@"PLAYER -> %@",playing?@"PLAY":@"PAUSE");}];
  [a run];}}
