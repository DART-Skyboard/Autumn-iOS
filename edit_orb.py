import pathlib
p = pathlib.Path('/tmp/autumn-orb/Sources/AutumnApp/BRPNSceneViewModel.swift')
s = p.read_text()
start = s.index('        let sdfPlane = SCNPlane')
end = s.index('        // LEMAC 3D maze at core')
new = '''        let sdfPlane = SCNPlane(width: 1.4, height: 1.4)
        let sdfMat = SCNMaterial()
        sdfMat.isDoubleSided = true
        sdfMat.blendMode = .add
        sdfMat.writesToDepthBuffer = false
        sdfMat.lightingModel = .constant
        sdfMat.diffuse.contents = UIColor.clear
        // SceneKit shader modifiers are Metal Shading Language
        // (float2/float3), NOT GLSL (vec2/vec3): the GLSL version
        // failed to compile and SceneKit rendered the plane as a
        // solid magenta square. Miss = alpha 0, never magenta.
        sdfMat.shaderModifiers = [.fragment: """
        #pragma body
        float orbT = scn_frame.time;
        float2 orbUV = _surface.diffuseTexcoord * 2.0 - 1.0;
        float3 orbRO = float3(0.0, 0.0, 2.6);
        float3 orbRD = normalize(float3(orbUV, -1.6));
        float orbDist = 0.0;
        float orbHit = 0.0;
        float3 orbP = orbRO;
        for (int i = 0; i < 32; i++) {
            orbP = orbRO + orbRD * orbDist;
            float d = 1e5;
            for (int j = 0; j < 5; j++) {
                float fi = float(j);
                float3 c = float3(sin(orbT*0.6+fi*1.7),
                                  cos(orbT*0.48+fi*2.3),
                                  sin(orbT*0.36+fi)) * 0.3;
                float r = 0.34 + 0.1 * sin(orbT*0.6+fi*3.0);
                float sd = length(orbP - c) - r;
                float h = clamp(0.5 + 0.5*(d-sd)/0.45, 0.0, 1.0);
                d = mix(d, sd, h) - 0.45*h*(1.0-h);
            }
            if (d < 0.002) { orbHit = 1.0; break; }
            orbDist += max(d * 0.9, 0.01);
            if (orbDist > 5.0) break;
        }
        if (orbHit < 0.5) {
            _output.color = float4(0.0, 0.0, 0.0, 0.0);
        } else {
            // Liquid metal: gradient normal from the SDF field,
            // fresnel reflection over a teal-to-gold environment.
            float eps = 0.012;
            float3 grad = float3(0.0);
            for (int axis = 0; axis < 3; axis++) {
                float3 off = float3(axis == 0 ? eps : 0.0,
                                    axis == 1 ? eps : 0.0,
                                    axis == 2 ? eps : 0.0);
                float dPlus = 1e5;
                float dMinus = 1e5;
                for (int j = 0; j < 5; j++) {
                    float fi = float(j);
                    float3 c = float3(sin(orbT*0.6+fi*1.7),
                                      cos(orbT*0.48+fi*2.3),
                                      sin(orbT*0.36+fi)) * 0.3;
                    float r = 0.34 + 0.1 * sin(orbT*0.6+fi*3.0);
                    float sdP = length(orbP + off - c) - r;
                    float hP = clamp(0.5 + 0.5*(dPlus-sdP)/0.45, 0.0, 1.0);
                    dPlus = mix(dPlus, sdP, hP) - 0.45*hP*(1.0-hP);
                    float sdM = length(orbP - off - c) - r;
                    float hM = clamp(0.5 + 0.5*(dMinus-sdM)/0.45, 0.0, 1.0);
                    dMinus = mix(dMinus, sdM, hM) - 0.45*hM*(1.0-hM);
                }
                grad[axis] = dPlus - dMinus;
            }
            float3 orbN = normalize(grad);
            float3 orbV = normalize(orbRO - orbP);
            float fres = pow(1.0 - clamp(dot(orbN, orbV), 0.0, 1.0), 3.0);
            float3 refl = reflect(-orbV, orbN);
            float envMix = clamp(refl.y * 0.5 + 0.5, 0.0, 1.0);
            float3 env = mix(float3(0.02, 0.35, 0.45),
                             float3(1.0, 0.85, 0.4), envMix);
            float3 base = mix(float3(0.0, 0.75, 0.9),
                              float3(0.9, 0.95, 1.0), fres);
            float3 lightDir = normalize(float3(0.5, 0.8, 0.6));
            float spec = pow(clamp(dot(refl, lightDir), 0.0, 1.0), 48.0);
            float3 col = base * 0.35 + env * (0.25 + fres * 0.9)
                + float3(1.0) * spec;
            _output.color = float4(col, 0.9);
        }
        """]
        sdfPlane.materials = [sdfMat]
        let sdfNode = SCNNode(geometry: sdfPlane)
        sdfNode.name = "sdf-fluid-orb"
        sdfNode.constraints = [SCNBillboardConstraint()]
        sdfNode.renderingOrder = 2
        scene.rootNode.addChildNode(sdfNode)

'''
p.write_text(s[:start] + new + s[end:])
print('ok')
