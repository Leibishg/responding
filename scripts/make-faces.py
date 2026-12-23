# Makes docs/face/2/find.onnx and know.onnx, small enough for a phone, out of two
# models of OpenCV Zoo (https://github.com/opencv/opencv_zoo):
#   face_detection_yunet_2023mar.onnx    YuNet by Shiqi Yu, MIT License
#     sha256 8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4
#   face_recognition_sface_2021dec.onnx  SFace by Yaoyao Zhong, Apache License 2.0
#     sha256 0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79
# python3 scripts/make-faces.py yunet.onnx sface.onnx docs/face/2     (needs numpy, onnx, onnxruntime)
import sys,os,numpy as np,onnx,onnxruntime as ort
from onnx import numpy_helper as nh, helper, TensorProto
src_find,src_know,out=sys.argv[1:4]
m=onnx.load(src_find); d=m.graph.input[0].type.tensor_type.shape.dim
for i,n in((2,'h'),(3,'w')): d[i].ClearField('dim_value'); d[i].dim_param=n       # any size of picture
for o in m.graph.output: q=o.type.tensor_type.shape.dim[1]; q.ClearField('dim_value'); q.dim_param='n_'+o.name
del m.graph.value_info[:]; onnx.checker.check_model(m); onnx.save(m,out+'/find.onnx')
m=onnx.load(src_know); ini={i.name for i in m.graph.initializer}
keep=[i for i in m.graph.input if i.name not in ini]; del m.graph.input[:]; m.graph.input.extend(keep); onnx.save(m,out+'/t.onnx')
so=ort.SessionOptions(); so.graph_optimization_level=ort.GraphOptimizationLevel.ORT_ENABLE_BASIC; so.optimized_model_filepath=out+'/t2.onnx'; so.log_severity_level=3
ort.InferenceSession(out+'/t.onnx',so,providers=['CPUExecutionProvider'])
m=onnx.load(out+'/t2.onnx'); g=m.graph; W={i.name:i for i in g.initializer}
for op in m.opset_import:
    if op.domain in('','ai.onnx'): op.version=13
for op in [o for o in m.opset_import if o.domain not in('','ai.onnx')]: m.opset_import.remove(op)
new=[]; n8=0
for n in g.node:
    if n.op_type in('Conv','Gemm') and n.input[1] in W:
        w=nh.to_array(W[n.input[1]]).astype(np.float32); f=w.reshape(w.shape[0],-1); s=np.maximum(np.abs(f).max(1),1e-9)/127
        q=np.clip(np.round(f/s[:,None]),-127,127).astype(np.int8).reshape(w.shape); nm=n.input[1]
        g.initializer.remove(W[nm]); g.initializer.extend([nh.from_array(q,nm+'_8'),nh.from_array(s.astype(np.float32),nm+'_s'),nh.from_array(np.zeros(len(s),np.int8),nm+'_z')])
        new.append(helper.make_node('DequantizeLinear',[nm+'_8',nm+'_s',nm+'_z'],[nm],name=nm+'_dq',axis=0)); n8+=q.size
nodes=new+list(g.node); del g.node[:]; g.node.extend(nodes); del g.value_info[:]
onnx.checker.check_model(m); onnx.save(m,out+'/know.onnx')
for f in('t.onnx','t2.onnx'): os.remove(out+'/'+f)
import collections; print(collections.Counter(n.op_type for n in g.node),n8,{f:os.path.getsize(out+'/'+f) for f in('find.onnx','know.onnx')})
