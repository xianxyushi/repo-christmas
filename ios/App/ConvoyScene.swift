import SceneKit
import UIKit

// The camera rides alongside the van. Loop distances are exact multiples of the
// road module length so the scenery can wrap behind the fog.
final class ConvoyScene: SCNView {
    init(){
        super.init(frame:.zero,options:nil)
        isUserInteractionEnabled=false
        preferredFramesPerSecond=24
        let world=SCNScene()
        scene=world
        let root=world.rootNode
        let fog=UIColor(red:0.76,green:0.76,blue:0.71,alpha:1)
        world.background.contents=fog
        world.fogColor=fog; world.fogStartDistance=9; world.fogEndDistance=26
        let cam=SCNNode()
        let optics=SCNCamera()
        optics.fieldOfView=30;optics.zFar=65
        optics.wantsHDR=true;optics.bloomIntensity=0.55;optics.bloomThreshold=0.84;optics.bloomBlurRadius=8
        cam.camera=optics;cam.position=SCNVector3(-7,2.15,8.5)
        root.addChildNode(cam);cam.look(at:SCNVector3(-2,1.45,-1.6));pointOfView=cam
        func light(_ type:SCNLight.LightType,_ power:CGFloat,_ color:UIColor,_ p:SCNVector3)->SCNNode{
            let n=SCNNode(),l=SCNLight()
            l.type=type;l.intensity=power;l.color=color
            n.light=l;n.position=p;root.addChildNode(n);return n
        }
        _=light(.ambient,510,UIColor(red:0.76,green:0.81,blue:1,alpha:1),SCNVector3Zero)
        let sun=light(.directional,810,UIColor(red:1,green:0.88,blue:0.65,alpha:1),SCNVector3(-6,9,3))
        sun.look(at:SCNVector3Zero)
        func paint(_ hex:Int,_ glow:CGFloat=0)->SCNMaterial{
            let m=SCNMaterial()
            let c=UIColor(red:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
            m.diffuse.contents=c;m.lightingModel = .lambert
            if glow>0 {m.emission.contents=c;m.emission.intensity=glow}
            return m
        }
        let chassis=paint(0x282831),body=paint(0x663b2b),red=paint(0xa64c25),metal=paint(0x66655b)
        let rubber=paint(0x111117),glass=paint(0x172735),gold=paint(0xffaf29,0.55),bulb=paint(0xffe994,2)
        let pine=paint(0x243633),snow=paint(0xacb6bd),tar=paint(0x514f50),white=paint(0xece3be)
        func group(_ parent:SCNNode,_ x:Float=0,_ y:Float=0,_ z:Float=0)->SCNNode{
            let node=SCNNode();node.position=SCNVector3(x,y,z);parent.addChildNode(node);return node
        }
        @discardableResult func part(_ parent:SCNNode,_ geometry:SCNGeometry,_ mat:SCNMaterial,_ x:Float,_ y:Float,_ z:Float)->SCNNode{
            let node=group(parent,x,y,z);geometry.firstMaterial=mat;node.geometry=geometry;return node
        }
        @discardableResult func block(_ parent:SCNNode,_ mat:SCNMaterial,_ x:Float,_ y:Float,_ z:Float,_ w:CGFloat,_ h:CGFloat,_ d:CGFloat,_ edge:CGFloat=0)->SCNNode{
            part(parent,SCNBox(width:w,height:h,length:d,chamferRadius:edge),mat,x,y,z)
        }
        func disk(_ radius:CGFloat,_ height:CGFloat)->SCNCylinder {
            let g=SCNCylinder(radius:radius,height:height);g.radialSegmentCount=14;return g
        }
        func loop(_ node:SCNNode,_ action:SCNAction){node.runAction(.repeatForever(action))}
        let van=group(root)
        loop(van,.sequence([.moveBy(x:0,y:0.027,z:0,duration:0.31),.moveBy(x:0,y:-0.027,z:0,duration:0.31)]))
        block(van,chassis,0,0.66,0,4.85,0.36,2.18,0.09)
        block(van,body,0.71,1.7,0,3.22,2.05,2.06,0.14)
        block(van,red,-1.54,1.54,0,1.63,1.83,2.14,0.19)
        block(van,chassis,-1.54,2.47,0,1.88,0.16,2.24,0.06)
        block(van,glass,-2.36,1.96,0,0.05,0.67,1.83,0.02)
        block(van,metal,-2.4,1.95,0,0.06,0.7,0.065)
        block(van,rubber,-2.41,1.19,0,0.16,0.65,1.12,0.06)
        for i in 0..<4 {block(van,metal,-2.5,0.98+Float(i)*0.14,0,0.04,0.045,1.0)}
        block(van,chassis,-2.47,0.75,0,0.26,0.25,2.33,0.05)
        for side:Float in [-1,1] {
            block(van,glass,-1.53,1.96,side*1.07,1.19,0.65,0.045,0.02)
            block(van,metal,-1.09,1.47,side*1.09,0.26,0.05,0.06)
            block(van,gold,0.68,1.13,side*1.04,3.04,0.09,0.035)
            for x:Float in [-0.74,2.1] {block(van,metal,x,1.93,side*1.04,0.08,1.44,0.05)}
            for j in 0..<5 {block(van,chassis,1.58,1.56+Float(j)*0.15,side*1.05,0.6,0.07,0.04)}
            block(van,bulb,-2.405,1.23,side*0.8,0.12,0.35,0.34,0.055)
            let beam=light(.spot,1750,UIColor(red:1,green:0.83,blue:0.45,alpha:1),SCNVector3(-2.56,1.22,side*0.8))
            beam.light?.spotOuterAngle=55;beam.light?.spotInnerAngle=18
            beam.light?.attenuationEndDistance=10
            beam.look(at:SCNVector3(-5.4,0,side*1.05))
            for axle:Float in [-1.6,0.85,1.82] {
                let wheel=group(root,axle,0.47,side*1.05)
                part(wheel,disk(0.47,0.38),rubber,0,0,0).eulerAngles.x = .pi/2
                part(wheel,disk(0.255,0.41),metal,0,0,0).eulerAngles.x = .pi/2
                block(wheel,chassis,0,0,side*0.216,0.4,0.09,0.035)
                loop(wheel,.rotateBy(x:0,y:0,z:2*CGFloat.pi,duration:0.59))
            }
        }
        // Painted parcel stencil, roof aerial, cargo rack and signal lamps.
        block(van,white,0.23,1.93,1.05,1.02,0.72,0.035)
        block(van,red,0.23,1.93,1.08,0.13,0.73,0.04)
        block(van,red,0.23,2.03,1.08,1.03,0.11,0.04)
        block(van,chassis,0.67,2.78,0,3.12,0.13,1.88)
        block(van,metal,1.28,3.14,0,0.065,0.85,0.065)
        let dish=part(van,disk(0.49,0.11),metal,1.28,3.42,0)
        dish.eulerAngles.z=0.78
        block(van,rubber,-0.73,3.13,0.83,0.034,1.24,0.034)
        let beacon=part(van,disk(0.13,0.19),gold,-1.54,2.64,0.72)
        loop(beacon,.sequence([.fadeOpacity(to:0.42,duration:0.48),.fadeOpacity(to:1,duration:0.32)]))
        block(root,tar,0,-0.09,0,80,0.16,8)
        block(root,snow,0,-0.2,-11,80,0.36,14)
        block(root,rubber,0,0,0,4.6,0.015,2.1)
        let module=SCNNode()
        block(module,white,0,0,-1.75,2.85,0.018,0.11)
        block(module,white,0,0,3,6,0.018,0.09)
        for i in 0..<6 {
            let x=Float(i)-3,z:Float = i%2==0 ? -7 : -11
            let height=CGFloat(4+i%3)
            block(module,body,x,0.8,z,0.23,1.6,0.23)
            let tree=SCNCone(topRadius:0,bottomRadius:1.55,height:height);tree.radialSegmentCount=6
            part(module,tree,pine,x,Float(height/2)+0.75,z)
            let cap=SCNCone(topRadius:0,bottomRadius:0.91,height:height*0.6);cap.radialSegmentCount=6
            part(module,cap,snow,x,Float(height*0.7)+0.80,z)
        }
        block(module,metal,1,0.6,-4,0.1,1.2,0.1)
        block(module,gold,1,1.11,-4,0.12,0.16,0.12)
        let road=group(root)
        let batch=module.flattenedClone()
        for i in -5...5 {let node=batch.clone();node.position.x=Float(i*6);road.addChildNode(node)}
        loop(road,.sequence([.moveBy(x:6,y:0,z:0,duration:1.2),.moveBy(x:-6,y:0,z:0,duration:0)]))
        let flakes=SCNParticleSystem()
        flakes.birthRate=62;flakes.particleLifeSpan=3.4;flakes.particleSize=0.027
        flakes.particleColor = .white;flakes.emitterShape=SCNBox(width:18,height:1,length:10,chamferRadius:0)
        flakes.birthDirection = .constant;flakes.emittingDirection=SCNVector3(0.85,-0.53,0)
        flakes.particleVelocity=3.4;flakes.spreadingAngle=10
        group(root,-4,5,0).addParticleSystem(flakes)
        isPlaying=true
    }
    required init?(coder:NSCoder){fatalError()}
}
