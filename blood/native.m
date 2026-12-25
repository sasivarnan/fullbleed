// AppKit draws the runs supplied by Blood. Both native text views share one
// Markdown buffer, tab generation, selection mapping and undo history.
@interface NativeText : NSTextView
@property BOOL source, resizing;
@property NSTrackingArea *actionTracking;
@property NSData *starts;
@property NSArray<NSDictionary *> *cards;
@end
static NativeText *sourceText,*pageText;
static NSScrollView *sourceScroll,*pageScroll;
static NSDictionary *palette;
// TextKit notifications invalidate the current layout. Blood owns the page
// and batches reflow requests until the input queue drains.
static bool pageReady,needsLayout,revealAfterLayout;
static NSString *revision, *pathForImages, *lastSource;
static NSNumber *generation;
static BOOL updating,syncing;
static NSMutableDictionary *undoManagers;
static NSUndoManager *history;
static NSData *ranges,*fences;
static Key visualDraft[3];
static Key pendingTable;
void fullbleed_set_draft(Key header,Key diagram,bool pending){
    visualDraft[0]=header;visualDraft[1]=diagram;visualDraft[2]=pending;
}
static NSColor *ink(NSString *key){return fullbleed_rgb(palette[key]?:@"#888888");}
NSColor *fullbleed_ink(NSString *name){return ink(name);}
static BOOL visual(void){return [mode isEqual:@"visual"];}
void fullbleed_layout_state(bool ready,bool dirty,bool reveal){
    pageReady=ready;needsLayout=dirty;revealAfterLayout=reveal;
}
void fullbleed_syncing(bool value){syncing=value;}
extern void fullbleed_redraw(bool);
static NSString *copied;
extern void focusEditor(void);
static NSPanel *imagePanel;
void fullbleed_keep_panel(NSPanel *panel){imagePanel=panel;}
static NSCache *syntaxCache;
extern Key fullbleed_line_at(const Key *,size_t,Key);
Key fullbleed_find_line(NSData *lines,Key pos){return fullbleed_line_at(lines.bytes,lines.length/sizeof(Key),pos);}
Key fullbleed_start_line(NSData *lines,Key i){return i<lines.length/sizeof(Key)?((const Key *)lines.bytes)[i]:0;}
_Static_assert(sizeof(NSRange)==2*sizeof(Key),"TextKit requires 64-bit ranges");
#define DISPLAY_SPANS ranges.bytes,ranges.length/sizeof(Key),fences.bytes,fences.length/sizeof(Key)
#include "slash.m"
#include "panes.m"
extern void fullbleed_track_view(id,bool);
extern bool fullbleed_pointer(id,id,bool,bool);
extern bool fullbleed_source_return(id,bool,const Key *,size_t);
extern bool fullbleed_source_table_break(id);
static NSTextTableBlock *tableBlock(NativeText *view,NSUInteger pos){
    if(pos>=view.string.length)return nil;
    NSParagraphStyle *style=[view.textStorage attribute:NSParagraphStyleAttributeName atIndex:pos effectiveRange:NULL];
    NSTextBlock *block=style.textBlocks.lastObject;
    return [block isKindOfClass:NSTextTableBlock.class]?(NSTextTableBlock *)block:nil;
}
static NSTextTableBlock *visualCell(NativeText *view,NSRange r){
    if(view.source || !visual() || !view.editable || updating || !generation || view.hasMarkedText)return nil;
    NSTextTableBlock *block=tableBlock(view,r.location);
    if(r.length && block!=tableBlock(view,NSMaxRange(r)))return nil;
    return block;
}
static NSUInteger cellEnd(NativeText *view,NSRange r){
    if(r.length || !pageReady || r.location>=view.string.length)return 0;
    return [[view.textStorage attribute:@"FBCellEnd" atIndex:r.location effectiveRange:NULL] unsignedIntegerValue];
}
void editorEvent(NSString *,NSRange,id,NSRange);
@implementation NativeText
// Tiling a scroll bar resizes its NSTextView. AppKit then tries to center
// the insertion point, consuming the top inset or jumping a restored tab.
- (void)setFrameSize:(NSSize)size{
    BOOL nested=self.resizing;
    self.resizing=YES;
    [super setFrameSize:size];
    self.resizing=nested;
}
- (BOOL)scrollRectToVisible:(NSRect)rect{
    if(self.resizing)return NO;
    return [super scrollRectToVisible:rect];
}
- (void)keyDown:(NSEvent *)event{
    if(quickKey(event))return;
    NSEventModifierFlags modifiers=event.modifierFlags &
        (NSEventModifierFlagOption|NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagShift);
    if((event.keyCode==36 || event.keyCode==76) && modifiers==NSEventModifierFlagOption && self.selectedRanges.count==1){
        if(self.source && self.editable && !updating && generation && fullbleed_source_table_break(self))return;
        NSRange r=self.selectedRange;
        NSTextTableBlock *block=visualCell(self,r);
        if(block){
            editorEvent(@"tableInput",r,@"<br>",NSMakeRange(cellEnd(self,r),0));
            return;
        }
    }
    [super keyDown:event];
}
- (void)insertNewline:(id)sender {
    if(self.source && self.editable && !updating && generation && self.selectedRanges.count==1 &&
       fullbleed_source_return(self,pageReady,fences.bytes,fences.length/sizeof(Key)))return;
    [super insertNewline:sender];
}

- (void)drawViewBackgroundInRect:(NSRect)rect {
    [super drawViewBackgroundInRect:rect];
    extern void fullbleed_background(NativeText *,const NSRect *,bool,NSData *,bool,NSDictionary *,NSString *,bool,double);
    fullbleed_background(self,&rect,self.source,self.starts,visual(),preferences,copied,[palette[@"dark"] boolValue],geometry.zoom);
}
- (void)updateTrackingAreas{
    [super updateTrackingAreas];
    if(!self.source)fullbleed_track_view(self,false);
}
- (void)cursorUpdate:(NSEvent *)event{
    if(self.source)[super cursorUpdate:event];
    else fullbleed_pointer(self,event,true,false);
}
- (void)mouseMoved:(NSEvent *)event{
    [super mouseMoved:event];
    if(!self.source)[self cursorUpdate:event];
}
- (void)mouseDown:(NSEvent *)event {
    dismissQuick();
    if(self.source || !fullbleed_pointer(self,event,false,!visual() && pageReady))[super mouseDown:event];
}
@end

void fullbleed_copied(NativeText *view,NSString *text){
    copied=text;
    [view setNeedsDisplay:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{copied=nil;[view setNeedsDisplay:YES];});
}

#include "textkit.m"
#include "editing.m"

#include "scroller.m"
extern void startEditor(void);
void fullbleed_attach_editor(id delegate,id cache,id managers,NSScrollView *source,NSScrollView *page){
    editorDelegate=delegate;syntaxCache=cache;undoManagers=managers;
    sourceScroll=source;pageScroll=page;
    sourceText=source.documentView;pageText=page.documentView;
}
typedef struct {
    __unsafe_unretained id source,preview,editor,reader,window,history,undoManagers,syntaxCache,imagePanel,preferences;
    __unsafe_unretained id revision,path;
    Key tab;
    double zoom;
    bool visual,start,ready,reveal;
    Key header,diagram;
    bool pending,dirty,updating,syncing;
} EditorSurfaces;
EditorSurfaces fullbleed_views(void){
    return (EditorSurfaces){sourceText,pageText,sourceScroll,pageScroll,window,history,undoManagers,syntaxCache,imagePanel,preferences,
        revision,pathForImages,generation.unsignedLongLongValue,geometry.zoom,
        visual(),[mode isEqual:@"start"],pageReady,revealAfterLayout,
        visualDraft[0],visualDraft[1],visualDraft[2],needsLayout,updating,syncing};
}
void fullbleed_keep_style(id name,id prefs,id theme,id view){
    appearance=name;preferences=prefs;palette=theme;mode=view;
}
void fullbleed_begin_tab(NSNumber *tab,NSString *path,NSUndoManager *manager){
    generation=tab;pathForImages=path;history=manager;
    pendingTable=0;
}
void fullbleed_clear_generation(void){generation=nil;}
void fullbleed_document_path(NSString *path){pathForImages=path;}
NSDictionary *fullbleed_html_attributes(void){return @{NSDocumentTypeDocumentAttribute:NSHTMLTextDocumentType};}
