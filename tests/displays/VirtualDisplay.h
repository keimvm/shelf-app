// Private CoreGraphics classes, for this test only. The product uses public API alone.
@import CoreGraphics;
@import Foundation;

@interface CGVirtualDisplayDescriptor : NSObject
@property (strong) dispatch_queue_t queue;
@property (copy) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh;
@property unsigned int vendorID, productID, serialNum;
@property CGSize sizeInMillimeters;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (copy) NSArray<CGVirtualDisplayMode *> *modes;
@property unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property (readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end
