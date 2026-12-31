"""Build-time check that the Object Detection API works in this image.

Runs during `docker build`. If anything here fails, the build fails, so a broken
image is never pushed to ECR or used for a (paid) training job.
"""
import sys

import tensorflow as tf

print("Python", sys.version.split()[0], "| TensorFlow", tf.__version__)

import tf_slim  # noqa: E402
from object_detection import exporter_lib_v2, model_lib_v2  # noqa: E402,F401
from object_detection.core import preprocessor  # noqa: E402,F401
from object_detection.data_decoders import tf_example_decoder  # noqa: E402
from object_detection.utils import dataset_util  # noqa: E402

print("tf_slim", getattr(tf_slim, "__version__", "unknown"))

# Decode a tiny TFRecord example inside a tf.function, the same code path the
# training input pipeline uses (tf_slim's image decoder calls `case`, which
# broke with tf-slim 1.1.0 on TF 2.15).
image = tf.io.encode_jpeg(tf.zeros([8, 8, 3], tf.uint8)).numpy()
example = tf.train.Example(features=tf.train.Features(feature={
    "image/encoded": dataset_util.bytes_feature(image),
    "image/format": dataset_util.bytes_feature(b"jpeg"),
    "image/height": dataset_util.int64_feature(8),
    "image/width": dataset_util.int64_feature(8),
    "image/object/bbox/xmin": dataset_util.float_list_feature([0.1]),
    "image/object/bbox/ymin": dataset_util.float_list_feature([0.1]),
    "image/object/bbox/xmax": dataset_util.float_list_feature([0.9]),
    "image/object/bbox/ymax": dataset_util.float_list_feature([0.9]),
    "image/object/class/label": dataset_util.int64_list_feature([1]),
})).SerializeToString()

decoder = tf_example_decoder.TfExampleDecoder()
decoded = tf.function(decoder.decode)(tf.constant(example))
assert tuple(decoded["image"].shape) == (8, 8, 3), decoded["image"].shape
assert decoded["groundtruth_boxes"].shape[0] == 1, decoded["groundtruth_boxes"].shape
print("TFRecord decode OK")
