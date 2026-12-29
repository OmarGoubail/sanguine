extern int ink_drop(void *, size_t);
static BOOL ink_open_urls(NSArray<NSURL *> *urls) {
  NSMutableString *list = [NSMutableString string];
  for (NSURL *url in urls) {
    if (url.isFileURL &&
        [url.pathExtension.lowercaseString isEqualToString:@"epub"])
      [list appendFormat:@"%@\r\n", url.absoluteString];
  }
  return list.length &&
         ink_drop((void *)list.UTF8String,
                  [list lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
}

@implementation UiMetalView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
  return [sender.draggingPasteboard
             canReadObjectForClasses:@[ [NSURL class] ]
                             options:@{
                               NSPasteboardURLReadingFileURLsOnlyKey : @YES
                             }]
             ? NSDragOperationCopy
             : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
  return ink_open_urls([sender.draggingPasteboard
      readObjectsForClasses:@[ [NSURL class] ]
                    options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}]);
}
