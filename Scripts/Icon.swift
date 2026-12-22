// Build-time vector artwork only. No worker image data passes through this script.
import AppKit
import ImageIO
let space=CGColorSpace(name:CGColorSpace.sRGB)!
let g=CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->CGColor{CGColor(red:r/255,green:g/255,blue:b/255,alpha:1)}
let navy=color(18,35,81),blue=color(14,117,164),mint=color(111,255,224),ice=color(245,255,255)
let gradient=CGGradient(colorsSpace:space,colors:[blue,navy] as CFArray,locations:[0,1])!
g.drawLinearGradient(gradient,start:CGPoint(x:140,y:1024),end:CGPoint(x:860,y:0),options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
g.setLineWidth(84);g.setLineCap(.round);g.setLineJoin(.round)
func stroke(_ pts:[(Int,Int)],_ c:CGColor){
    g.setStrokeColor(c)
    g.addLines(between:pts.map{CGPoint(x:$0.0,y:$0.1)})
    g.strokePath()
}
g.setStrokeColor(ice)
g.addPath(CGPath(roundedRect:CGRect(x:190,y:190,width:644,height:644),cornerWidth:175,cornerHeight:175,transform:nil))
g.strokePath()
stroke([(360,664),(458,566),(360,566)],mint)
stroke([(458,566),(458,664)],mint)
stroke([(664,360),(566,458),(664,458)],mint)
stroke([(566,458),(566,360)],mint)
let url=URL(fileURLWithPath:"App/Assets.xcassets/AppIcon.appiconset/Icon.png")
let dest=CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
CGImageDestinationAddImage(dest,g.makeImage()!,nil)
precondition(CGImageDestinationFinalize(dest))
