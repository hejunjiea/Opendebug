#import <Foundation/Foundation.h>

// Runs only inside the disposable OCR worker. Input is an upright PNG screenshot in a
// top-left normalized coordinate space; output boxes use the same normalized space.
@interface VisionOCR : NSObject
- (NSDictionary *)recognize:(NSDictionary *)request;
@end
